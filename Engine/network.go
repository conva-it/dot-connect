package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"time"
)

// Deliberately narrow capability surface. No custom roots, proxy or address
// override on the wire. The fake resolver and dialer exist only in tests.
type network struct {
	lookup func(context.Context, string, string) ([]netip.Addr, error)
	dial   func(context.Context, string, string) (net.Conn, error)
	roots  *x509.CertPool
}

func production() network {
	dialer := &net.Dialer{Timeout: 4 * time.Second}
	return network{lookup: net.DefaultResolver.LookupNetIP, dial: dialer.DialContext}
}

func hostname(host string) bool {
	if len(host) > 253 || !strings.Contains(host, ".") || strings.IndexFunc(host, func(r rune) bool { return r > 127 }) >= 0 {
		return false
	}
	host = strings.ToLower(host)
	for _, suffix := range []string{"localhost", "local", "internal", "localdomain", "home", "invalid", "test", "onion", "lan", "arpa", "example"} {
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return false
		}
	}
	parts := strings.Split(host, ".")
	for _, label := range parts {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for i := 0; i < len(label); i++ {
			b := label[i]
			if !(b >= 'a' && b <= 'z' || b >= '0' && b <= '9' || b == '-') {
				return false
			}
		}
	}
	tld := parts[len(parts)-1]
	if len(tld) < 2 {
		return false
	}
	if strings.HasPrefix(tld, "xn--") {
		return true
	}
	return strings.Trim(tld, "abcdefghijklmnopqrstuvwxyz") == ""
}

var reserved = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("192.0.0.0/24"), netip.MustParsePrefix("192.0.2.0/24"),
	netip.MustParsePrefix("192.88.99.0/24"), netip.MustParsePrefix("198.18.0.0/15"),
	netip.MustParsePrefix("198.51.100.0/24"), netip.MustParsePrefix("203.0.113.0/24"),
	netip.MustParsePrefix("240.0.0.0/4"), netip.MustParsePrefix("2001::/23"),
	netip.MustParsePrefix("2001:db8::/32"), netip.MustParsePrefix("2002::/16"),
	netip.MustParsePrefix("3fff::/20"),
}
var globalV6 = netip.MustParsePrefix("2000::/3")

func public(addr netip.Addr) bool {
	if addr.Zone() != "" {
		return false
	}
	addr = addr.Unmap()
	if !addr.IsGlobalUnicast() || addr.IsPrivate() || (addr.Is6() && !globalV6.Contains(addr)) {
		return false
	}
	for _, p := range reserved {
		if p.Contains(addr) {
			return false
		}
	}
	return true
}

func failure(err error, otherwise string) string {
	var t net.Error
	if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &t) && t.Timeout()) {
		return "timeout"
	}
	return otherwise
}

func (n network) open(ctx context.Context, host string, port int) (net.Conn, string) {
	// Use an absolute lookup name to prevent search-domain expansion. Pin a
	// validated numeric address for each connect; TLS still verifies the FQDN.
	if !hostname(host) {
		return nil, "blocked_host"
	}
	host = strings.ToLower(host)
	ips, err := n.lookup(ctx, "ip", host+".")
	if err != nil || len(ips) == 0 {
		return nil, failure(err, "dns")
	}
	for _, ip := range ips {
		if !public(ip) {
			return nil, "blocked_host"
		}
	}
	var last error
	for _, ip := range ips {
		addr := net.JoinHostPort(ip.Unmap().String(), strconv.Itoa(port))
		conn, e := n.dial(ctx, "tcp", addr)
		if e != nil {
			last = e
			continue
		}
		deadline, ok := ctx.Deadline()
		if !ok || conn.SetDeadline(deadline) != nil {
			conn.Close()
			return nil, "network"
		}
		return conn, ""
	}
	return nil, failure(last, "network")
}

func (n network) secure(ctx context.Context, conn net.Conn, host string) (*tls.Conn, string) {
	c := tls.Client(conn, &tls.Config{ServerName: strings.ToLower(host), MinVersion: tls.VersionTLS12, RootCAs: n.roots})
	if err := c.HandshakeContext(ctx); err != nil {
		return nil, failure(err, "tls")
	}
	return c, ""
}
