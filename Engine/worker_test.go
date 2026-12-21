package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/netip"
	"strings"
	"testing"
	"time"
)

// Only in-memory net.Pipe peers. No OS listener, hosts file, external DNS,
// credentials, certificate files or real mail infrastructure.
func example() request {
	return request{
		Operation: "verify", Email: "a@example.com", Login: "imap-synthetic",
		Password: "test-with-\"-and-\\", IMAPHost: "imap.example.com", IMAPPort: 993,
		SMTPHost: "smtp.example.com", SMTPPort: 465, SMTPLogin: "smtp-synthetic",
		SMTPPassword: "separate-test", VerifySMTP: true,
	}
}

func payload(q request) io.Reader {
	b, err := json.Marshal(q)
	if err != nil {
		panic("synthetic JSON")
	}
	return bytes.NewReader(b)
}

func fixtureCert(t *testing.T) (*tls.Config, *x509.CertPool) {
	t.Helper()
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal("test signing key")
	}
	leaf := &x509.Certificate{
		SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames: []string{"imap.example.com", "smtp.example.com"},
	}
	der, err := x509.CreateCertificate(rand.Reader, leaf, leaf, pub, priv)
	if err != nil {
		t.Fatal("test certificate")
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal("parse test certificate")
	}
	roots := x509.NewCertPool()
	roots.AddCert(cert)
	cfg := &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: priv}}, MinVersion: tls.VersionTLS12}
	return cfg, roots
}

type script struct {
	t    *testing.T
	cfg  *tls.Config
	conn net.Conn
	buf  *bufio.Reader
}

func (s *script) send(line string) {
	s.t.Helper()
	if _, err := io.WriteString(s.conn, line+"\r\n"); err != nil {
		s.t.Error("server write")
	}
}
func (s *script) expect(line string) {
	s.t.Helper()
	read, err := s.buf.ReadString('\n')
	// Keep all transcript content, even synthetic credentials, off stdout.
	if err != nil || read != line+"\r\n" {
		s.t.Error("unexpected command or identity")
	}
}
func (s *script) closed() {
	s.t.Helper()
	if _, err := s.buf.ReadByte(); err == nil {
		s.t.Error("unexpected data after end")
	}
}
func (s *script) secure() bool {
	s.t.Helper()
	c := tls.Server(s.conn, s.cfg)
	if err := c.Handshake(); err != nil {
		return false
	}
	s.conn = c
	s.buf = bufio.NewReader(c)
	return true
}
func (s *script) imap(q request, plainAuth bool) {
	s.t.Helper()
	if !s.secure() {
		s.t.Error("TLS handshake")
		return
	}
	s.send("* OK Test server")
	s.expect("C CAPABILITY")
	if plainAuth {
		s.send("* CAPABILITY IMAP4rev1 AUTH=PLAIN\r\nC OK ready")
		s.expect("A AUTHENTICATE PLAIN")
		s.send("+ ")
		s.expect(plain(q.Login, q.Password))
	} else {
		s.send("* CAPABILITY IMAP4rev1\r\nC OK ready")
		s.expect("A LOGIN " + quoted(q.Login) + " " + quoted(q.Password))
	}
	s.send("A OK authorized")
	s.expect("B LIST \"\" \"*\"")
	s.send("* LIST (\\Noselect) \"/\" \"Fake\"\r\n* LIST () \"/\" \"INBOX\"\r\n* LIST () \"/\" {5}\r\nOther\r\nB OK success")
	s.expect("D LOGOUT")
	s.closed()
}

func (s *script) smtp(q request) {
	s.t.Helper()
	if q.SMTPPort == 587 {
		s.send("220 ready")
		s.expect("EHLO [127.0.0.1]")
		s.send("250-test\r\n250-AUTH PLAIN\r\n250 STARTTLS")
		s.expect("STARTTLS")
		s.send("220 begin")
	}
	if !s.secure() {
		s.t.Error("TLS handshake")
		return
	}
	if q.SMTPPort == 465 {
		s.send("220 ready")
	}
	s.expect("EHLO [127.0.0.1]")
	if q.SMTPPort == 587 {
		// Capabilities have changed after TLS.
		s.send("250-test\r\n250 AUTH LOGIN")
		s.expect("AUTH LOGIN")
		s.send("334 first")
		s.expect(b64(q.SMTPLogin))
		s.send("334 second")
		s.expect(b64(q.SMTPPassword))
	} else {
		s.send("250-test\r\n250 AUTH PLAIN LOGIN")
		s.expect("AUTH PLAIN " + plain(q.SMTPLogin, q.SMTPPassword))
	}
	s.send("235 done")
	s.expect("QUIT")
	s.closed()
}

func check(t *testing.T, q request, servers ...func(*script)) response {
	t.Helper()
	cfg, roots := fixtureCert(t)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	done := make(chan struct{}, len(servers))
	lookups, dials := 0, 0
	network := network{
		roots: roots,
		lookup: func(_ context.Context, network, host string) ([]netip.Addr, error) {
			if !strings.HasSuffix(host, ".") || network != "ip" {
				t.Error("not an absolute lookup")
			}
			lookups++
			return []netip.Addr{netip.MustParseAddr("1.1.1.1")}, nil
		},
		dial: func(_ context.Context, network, addr string) (net.Conn, error) {
			if dials == len(servers) {
				t.Fatal("unexpected dial")
			}
			port := q.IMAPPort
			if dials > 0 {
				port = q.SMTPPort
			}
			if addr != fmt.Sprintf("1.1.1.1:%d", port) || network != "tcp" {
				t.Fatal("did not pin address")
			}
			client, server := net.Pipe()
			server.SetDeadline(time.Now().Add(4 * time.Second))
			fn := servers[dials]
			dials++
			go func() {
				defer func() { server.Close(); done <- struct{}{} }()
				fn(&script{t, cfg, server, bufio.NewReader(server)})
			}()
			return client, nil
		},
	}
	r := run(ctx, payload(q), network)
	for i := 0; i < dials; i++ {
		<-done
	}
	if lookups != len(servers) || dials != len(servers) {
		t.Error("wrong number of outbound calls")
	}
	return r
}

func TestIMAPAndSMTP(t *testing.T) {
	for _, port := range []int{465, 587} {
		q := example()
		q.SMTPPort = port
		if port == 587 {
			q.SMTPPassword = ""
			q.SMTPLogin = ""
		}
		want := q
		if port == 587 {
			want.SMTPPassword = q.Password
			want.SMTPLogin = q.Login
		}
		r := check(t, q, func(s *script) { s.imap(q, port == 587) }, func(s *script) { s.smtp(want) })
		if r != (response{true, "ok", 2, true, true}) {
			t.Errorf("verification failed: %s", r.Code)
		}
	}
}

func TestOnlyOneAccountAndNoSMTP(t *testing.T) {
	for i := 0; i < 2; i++ {
		q := example()
		q.VerifySMTP = false
		q.Password += fmt.Sprint(i)
		q.Login += fmt.Sprint(i)
		r := check(t, q, func(s *script) { s.imap(q, true) })
		if r != (response{true, "ok", 2, true, false}) {
			t.Error("wrong scope")
		}
	}
}

func TestNoPlaintextFallback(t *testing.T) {
	q := example()
	q.SMTPPort = 587
	r := check(t, q, func(s *script) { s.imap(q, true) }, func(s *script) {
		s.send("220 ready")
		s.expect("EHLO [127.0.0.1]")
		s.send("250-mail\r\n250 AUTH PLAIN")
		s.closed()
	})
	if r != (response{false, "smtp_starttls", 2, true, false}) {
		t.Error("downgrade not prevented")
	}
}
func TestWrongTLSName(t *testing.T) {
	q := example()
	q.IMAPHost = "other.example.com"
	r := check(t, q, func(s *script) {
		if s.secure() {
			s.t.Error("wrong TLS name accepted")
		}
	})
	if r != (response{Code: "tls"}) {
		t.Error("TLS verification missing")
	}
}
func TestLoginFailureNoLeakOrRetry(t *testing.T) {
	q := example()
	r := check(t, q, func(s *script) {
		if !s.secure() {
			s.t.Error("handshake")
			return
		}
		s.send("* OK test")
		s.expect("C CAPABILITY")
		s.send("* CAPABILITY IMAP4rev1\r\nC OK ok")
		s.expect("A LOGIN " + quoted(q.Login) + " " + quoted(q.Password))
		s.send("A NO " + q.Password + " " + q.Email)
		s.closed()
	})
	if r != (response{Code: "imap_login"}) {
		t.Error("unredacted error or authentication not rejected")
	}
}
func TestUntrustedHosts(t *testing.T) {
	for _, host := range []string{"localhost", "box.local", "a.internal", "127.0.0.1", "1.1.1.1", "::1", "a@example.com", "a.com/", "foo..example.com", "mail.example.com:993", "mail.example.com\n", "a.localhost", "example.com."} {
		q := example()
		q.IMAPHost = host
		if run(context.Background(), payload(q), network{}).Code != "blocked_host" {
			t.Error("host accepted")
		}
	}
	for _, s := range []string{"::1", "::ffff:127.0.0.1", "fc00::1", "::", "fd00::1", "fe80::1", "64:ff9b::1234", "2001:db8::1", "3fff::1", "2002::1", "0.1.1.1", "10.0.0.1", "127.0.0.1", "100.64.0.1", "192.0.2.1", "192.168.10.1", "169.254.169.254", "198.18.1.1", "224.0.0.1", "240.0.0.1"} {
		n := network{lookup: func(context.Context, string, string) ([]netip.Addr, error) {
			return []netip.Addr{netip.MustParseAddr("1.1.1.1"), netip.MustParseAddr(s)}, nil
		}}
		if run(context.Background(), payload(example()), n).Code != "blocked_host" {
			t.Error("unsafe address accepted")
		}
	}
}
func TestRequest(t *testing.T) {
	q := example()
	raw, _ := json.Marshal(q)
	for _, s := range []string{
		"", strings.Repeat("x", requestLimit+1), string(raw) + "{}",
		strings.Replace(string(raw), "{", "{\"login\":\"extra\",", 1),
		strings.Replace(string(raw), "{", "{\"Login\":\"extra\",", 1),
		strings.Replace(string(raw), "{", "{\"send\":true,", 1),
		strings.Replace(string(raw), "993", "143", 1),
		strings.Replace(string(raw), "465", "25", 1),
		strings.Replace(string(raw), "true", "null", 1),
		strings.Replace(string(raw), q.Login, "x\\r\\nZ DELETE", 1),
	} {
		if run(context.Background(), strings.NewReader(s), network{}).Code != "invalid_request" {
			t.Error("bad input processed")
		}
	}
}
func TestTimeout(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), time.Millisecond*25)
	defer cancel()
	client, server := net.Pipe()
	defer server.Close()
	n := network{
		lookup: func(context.Context, string, string) ([]netip.Addr, error) {
			return []netip.Addr{netip.MustParseAddr("1.1.1.1")}, nil
		},
		dial: func(context.Context, string, string) (net.Conn, error) { return client, nil },
	}
	if run(ctx, payload(example()), n).Code != "timeout" {
		t.Error("stalled peer not timed out")
	}
}
