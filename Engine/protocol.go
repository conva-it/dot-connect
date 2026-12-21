package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/base64"
	"io"
	"net"
	"strconv"
	"strings"
)

type wire struct {
	r *bufio.Reader
	c net.Conn
}

func channel(c net.Conn) *wire {
	return &wire{bufio.NewReaderSize(io.LimitReader(c, 2<<20), 16384), c}
}

func (w *wire) command(line string) string {
	if len(line) > 12288 || strings.ContainsAny(line, "\x00\r\n") {
		return "protocol"
	}
	if _, err := io.WriteString(w.c, line+"\r\n"); err != nil {
		return failure(err, "network")
	}
	return ""
}

func (w *wire) line() (string, string) {
	b, err := w.r.ReadSlice('\n')
	if err != nil {
		return "", failure(err, "protocol")
	}
	s := string(b)
	if !strings.HasSuffix(s, "\r\n") {
		return "", "protocol"
	}
	s = strings.TrimSuffix(s, "\r\n")
	if strings.ContainsAny(s, "\x00\r\n") {
		return "", "protocol"
	}
	return s, ""
}

func b64(s string) string                { return base64.StdEncoding.EncodeToString([]byte(s)) }
func plain(user, password string) string { return b64("\x00" + user + "\x00" + password) }
func quoted(s string) string             { return strconv.Quote(s) }

// LIST may return non-ASCII folder names in an IMAP literal. Consume the
// length without materializing the name or interpreting it as protocol text.
func (w *wire) listLiteral(line string) string {
	if !strings.HasSuffix(line, "}") {
		return ""
	}
	pos := strings.LastIndex(line, " {")
	if pos < 0 {
		return "protocol"
	}
	n, err := strconv.ParseUint(line[pos+2:len(line)-1], 10, 16)
	if err != nil {
		return "protocol"
	}
	if _, e := io.CopyN(io.Discard, w.r, int64(n)); e != nil {
		return failure(e, "protocol")
	}
	_, code := w.line()
	return code
}

func (n network) imap(ctx context.Context, q request) (int, string) {
	raw, code := n.open(ctx, q.IMAPHost, q.IMAPPort)
	if code != "" {
		return 0, code
	}
	defer raw.Close()
	c, code := n.secure(ctx, raw, q.IMAPHost)
	if code != "" {
		return 0, code
	}
	w := channel(c)
	hello, code := w.line()
	if code != "" {
		return 0, code
	}
	if !strings.HasPrefix(strings.ToUpper(hello), "* OK ") {
		return 0, "protocol"
	}

	if e := w.command("C CAPABILITY"); e != "" {
		return 0, e
	}
	usePlain, disabled := false, false
	for {
		line, e := w.line()
		if e != "" {
			return 0, e
		}
		fields := strings.Fields(strings.ToUpper(line))
		if len(fields) < 2 {
			return 0, "protocol"
		}
		if fields[0] == "C" && fields[1] == "OK" {
			break
		}
		if fields[0] != "*" || fields[1] == "BYE" {
			return 0, "protocol"
		}
		if fields[1] == "CAPABILITY" {
			for _, f := range fields[2:] {
				if f == "AUTH=PLAIN" {
					usePlain = true
				}
				if f == "LOGINDISABLED" {
					disabled = true
				}
			}
		}
	}
	if usePlain {
		if e := w.command("A AUTHENTICATE PLAIN"); e != "" {
			return 0, e
		}
		prompt, e := w.line()
		if e != "" {
			return 0, e
		}
		if prompt != "+" && !strings.HasPrefix(prompt, "+ ") {
			return 0, "imap_login"
		}
		if e := w.command(plain(q.Login, q.Password)); e != "" {
			return 0, e
		}
	} else {
		// Only use quoted LOGIN for printable ASCII on an already verified
		// TLS transport. Never retry credentials after an unsuccessful AUTH.
		if disabled || strings.IndexFunc(q.Login+q.Password, func(r rune) bool { return r > 126 }) >= 0 {
			return 0, "imap_login"
		}
		if e := w.command("A LOGIN " + quoted(q.Login) + " " + quoted(q.Password)); e != "" {
			return 0, e
		}
	}
	if _, code := w.imapResult("A", "imap_login"); code != "" {
		return 0, code
	}
	if e := w.command("B LIST \"\" \"*\""); e != "" {
		return 0, e
	}
	folders, code := w.imapResult("B", "imap_list")
	if code == "" {
		w.command("D LOGOUT")
	}
	return folders, code
}

func (w *wire) imapResult(tag, failed string) (int, string) {
	count := 0
	for {
		line, e := w.line()
		if e != "" {
			return 0, e
		}
		head, tail, _ := strings.Cut(line, " ")
		kind, rest, _ := strings.Cut(tail, " ")
		if head == tag {
			if strings.EqualFold(kind, "OK") {
				return count, ""
			}
			return 0, failed
		}
		if head != "*" || strings.EqualFold(kind, "BYE") {
			return 0, failed
		}
		if tag == "B" && strings.EqualFold(kind, "LIST") {
			attrs, _, found := strings.Cut(rest, ") ")
			if !found || !strings.HasPrefix(attrs, "(") {
				return 0, "protocol"
			}
			if e := w.listLiteral(line); e != "" {
				return 0, e
			}
			if !strings.Contains(strings.ToUpper(attrs), "\\NOSELECT") {
				count++
			}
		}
	}
}

// Read a complete single/multiline reply. Reject invalid continuation codes
// and throw away cleartext EHLO capabilities after STARTTLS (RFC 3207).
func (w *wire) reply(expected int, failed string) (map[string]bool, string) {
	caps := make(map[string]bool)
	for i := 0; i < 100; i++ {
		s, e := w.line()
		if e != "" {
			return nil, e
		}
		if len(s) < 3 || len(s) > 3 && s[3] != ' ' && s[3] != '-' {
			return nil, "protocol"
		}
		if s[:3] != strconv.Itoa(expected) {
			return nil, failed
		}
		if i > 0 && expected == 250 && len(s) > 4 {
			fields := strings.Fields(strings.ToUpper(s[4:]))
			if len(fields) > 0 {
				switch fields[0] {
				case "STARTTLS":
					caps["STARTTLS"] = true
				case "AUTH":
					for _, method := range fields[1:] {
						caps["AUTH "+method] = true
					}
				}
			}
		}
		if len(s) == 3 || s[3] != '-' {
			return caps, ""
		}
	}
	return nil, "protocol"
}
func (w *wire) ehlo() (map[string]bool, string) {
	if e := w.command("EHLO [127.0.0.1]"); e != "" {
		return nil, e
	}
	return w.reply(250, "protocol")
}

func (n network) smtp(ctx context.Context, q request) string {
	raw, code := n.open(ctx, q.SMTPHost, q.SMTPPort)
	if code != "" {
		return code
	}
	defer raw.Close()
	if q.SMTPPort == 587 {
		w := channel(raw)
		if _, e := w.reply(220, "protocol"); e != "" {
			return e
		}
		caps, e := w.ehlo()
		if e != "" {
			return e
		}
		if !caps["STARTTLS"] {
			return "smtp_starttls"
		}
		if e := w.command("STARTTLS"); e != "" {
			return e
		}
		if _, e := w.reply(220, "smtp_starttls"); e != "" {
			return e
		}
		if w.r.Buffered() != 0 {
			return "smtp_starttls"
		}
	}
	c, e := n.secure(ctx, raw, q.SMTPHost)
	if e != "" {
		return e
	}
	return smtpAuth(c, q)
}

func smtpAuth(c *tls.Conn, q request) string {
	w := channel(c)
	if q.SMTPPort == 465 {
		if _, e := w.reply(220, "protocol"); e != "" {
			return e
		}
	}
	caps, e := w.ehlo()
	if e != "" {
		return e
	}
	var steps []string
	switch {
	case caps["AUTH PLAIN"]:
		steps = []string{"AUTH PLAIN " + plain(q.SMTPLogin, q.SMTPPassword)}
	case caps["AUTH LOGIN"]:
		steps = []string{"AUTH LOGIN", b64(q.SMTPLogin), b64(q.SMTPPassword)}
	default:
		return "smtp_auth"
	}
	for i, command := range steps {
		if e := w.command(command); e != "" {
			return e
		}
		expected := 334
		if i == len(steps)-1 {
			expected = 235
		}
		if _, e := w.reply(expected, "smtp_auth"); e != "" {
			return e
		}
	}
	w.command("QUIT")
	return ""
}
