// The app starts a fresh worker per account check. Only stdin and stdout are
// part of the interface. In particular, never forward network errors to the UI.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

type request struct {
	Operation    string `json:"operation"`
	Email        string `json:"email"`
	Login        string `json:"login"`
	IMAPHost     string `json:"imapHost"`
	IMAPPort     int    `json:"imapPort"`
	SMTPHost     string `json:"smtpHost"`
	SMTPPort     int    `json:"smtpPort"`
	SMTPLogin    string `json:"smtpLogin"`
	Password     string `json:"password"`
	SMTPPassword string `json:"smtpPassword"`
	VerifySMTP   bool   `json:"verifySMTP"`
}

type response struct {
	OK      bool   `json:"ok"`
	Code    string `json:"code"`
	Folders int    `json:"folders"`
	IMAP    bool   `json:"imap"`
	SMTP    bool   `json:"smtp"`
}

// Accommodate two 4096-byte passwords even after JSON quote escaping.
const requestLimit = 24576

func field(s string, max int) bool {
	return len(s) > 0 && len(s) <= max && !strings.ContainsRune(s, unicode.ReplacementChar) && strings.IndexFunc(s, unicode.IsControl) < 0
}

func parse(in io.Reader) (request, bool) {
	var req request
	raw, err := io.ReadAll(io.LimitReader(in, requestLimit+1))
	if err != nil || len(raw) > requestLimit || !utf8.Valid(raw) {
		return req, false
	}
	defer clear(raw)
	// Decode by exact key. The default struct decoder also accepts duplicate
	// keys and case variations, which are unsafe for account routing.
	keys := map[string]any{
		"operation": &req.Operation, "email": &req.Email, "login": &req.Login,
		"imapHost": &req.IMAPHost, "imapPort": &req.IMAPPort, "smtpHost": &req.SMTPHost,
		"smtpPort": &req.SMTPPort, "smtpLogin": &req.SMTPLogin, "password": &req.Password,
		"smtpPassword": &req.SMTPPassword, "verifySMTP": &req.VerifySMTP,
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if t, e := d.Token(); e != nil || t != json.Delim('{') {
		return req, false
	}
	for d.More() {
		t, e := d.Token()
		key, _ := t.(string)
		ptr, ok := keys[key]
		if e != nil || !ok {
			return req, false
		}
		delete(keys, key)
		var value json.RawMessage
		if d.Decode(&value) != nil || bytes.Equal(value, []byte("null")) || json.Unmarshal(value, ptr) != nil {
			return req, false
		}
	}
	if t, e := d.Token(); e != nil || t != json.Delim('}') {
		return req, false
	}
	if _, e := d.Token(); e != io.EOF {
		return req, false
	}
	if req.Operation != "verify" || req.IMAPPort != 993 || !field(req.Password, 4096) {
		return req, false
	}
	name, domain, ok := strings.Cut(req.Email, "@")
	if !ok || len(req.Email) > 254 || !field(name, 64) || strings.IndexFunc(name, func(r rune) bool { return r > 126 }) >= 0 ||
		strings.ContainsAny(name, " <>;,()[]:\\\"") || strings.Contains(name, "..") || strings.HasPrefix(name, ".") ||
		strings.HasSuffix(name, ".") || !hostname(domain) {
		return req, false
	}
	if req.Login == "" {
		req.Login = req.Email
	}
	if req.SMTPLogin == "" {
		req.SMTPLogin = req.Login
	}
	if req.SMTPPassword == "" {
		req.SMTPPassword = req.Password
	}
	if !field(req.Login, 512) || strings.TrimSpace(req.Login) != req.Login || !field(req.SMTPLogin, 512) || strings.TrimSpace(req.SMTPLogin) != req.SMTPLogin || !field(req.SMTPPassword, 4096) {
		return req, false
	}
	if req.VerifySMTP && req.SMTPPort != 465 && req.SMTPPort != 587 {
		return req, false
	}
	return req, true
}

func run(ctx context.Context, in io.Reader, netw network) (r response) {
	defer func() {
		if recover() != nil {
			r = response{Code: "internal"}
		}
	}()
	q, ok := parse(in)
	if !ok {
		return response{Code: "invalid_request"}
	}
	if !hostname(q.IMAPHost) || (q.VerifySMTP && !hostname(q.SMTPHost)) {
		return response{Code: "blocked_host"}
	}
	r.Folders, r.Code = netw.imap(ctx, q)
	if r.Code != "" {
		return r
	}
	r.IMAP = true
	if q.VerifySMTP {
		r.Code = netw.smtp(ctx, q)
		if r.Code != "" {
			return r
		}
		r.SMTP = true
	}
	r.OK = true
	r.Code = "ok"
	return r
}

func main() {
	ctx, cancel := context.WithTimeout(context.Background(), 23*time.Second)
	defer cancel()
	r := response{Code: "invalid_request"}
	if len(os.Args) == 1 {
		done := make(chan response, 1)
		go func() { done <- run(ctx, os.Stdin, production()) }()
		select {
		case r = <-done:
		case <-ctx.Done():
			r = response{Code: "timeout"}
		}
	}
	_ = json.NewEncoder(os.Stdout).Encode(r)
}
