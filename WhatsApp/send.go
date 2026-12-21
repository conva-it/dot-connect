package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"io"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"go.mau.fi/whatsmeow/types"
)

// The app alone owns the control pipes. Neither the reader nor any remote
// request can provide a destination address or call this protocol.
type command struct {
	op                         string
	enabled                    bool
	messageID                  string
	query, handle, text, token string
}

type contact struct {
	Handle string `json:"handle"`
	Name   string `json:"name"`
	Phone  string `json:"phone"`
}

type reply struct {
	Event    string     `json:"event"`
	Reason   string     `json:"reason,omitempty"`
	Enabled  *bool      `json:"enabled,omitempty"`
	Contacts *[]contact `json:"contacts,omitempty"`
	Name     string     `json:"name,omitempty"`
	Phone    string     `json:"phone,omitempty"`
	Text     string     `json:"text,omitempty"`
	Token    string     `json:"token,omitempty"`
	TTL      int        `json:"ttl,omitempty"`
}

// Require a flat object with exact, unique keys. encoding/json's normal
// struct decoder would accept case variants, duplicate keys and null.
func fields(line []byte) map[string]any {
	if !utf8.Valid(line) || len(line) > 16384 {
		return nil
	}
	d := json.NewDecoder(bytes.NewReader(line))
	if tok, err := d.Token(); err != nil || tok != json.Delim('{') {
		return nil
	}
	obj := make(map[string]any)
	for d.More() {
		key, err := d.Token()
		k, ok := key.(string)
		if !ok || err != nil || obj[k] != nil || len(obj) >= 3 {
			return nil
		}
		value, err := d.Token()
		if err != nil {
			return nil
		}
		switch v := value.(type) {
		case bool:
			obj[k] = v
		case string:
			if strings.ContainsRune(v, utf8.RuneError) {
				return nil
			}
			obj[k] = v
		default:
			return nil
		}
	}
	if end, err := d.Token(); err != nil || end != json.Delim('}') {
		return nil
	}
	if _, err := d.Token(); err != io.EOF {
		return nil
	}
	return obj
}

var handlePattern = regexp.MustCompile("^[0-9a-f]{32}$")
var tokenPattern = regexp.MustCompile("^[0-9a-f]{64}$")

func visible(text string, multiline bool) bool {
	for _, c := range text {
		if !(unicode.IsPrint(c) || multiline && c == '\n') || c == utf8.RuneError {
			return false
		}
	}
	return true
}

func parseCommand(line []byte) command {
	m := fields(line)
	op, _ := m["op"].(string)
	switch op {
	case "allow_send":
		if enabled, ok := m["enabled"].(bool); ok && len(m) == 2 {
			return command{op: op, enabled: enabled}
		}
	case "contacts":
		if query, ok := m["query"].(string); ok && len(m) == 2 && len(query) <= 80 && visible(query, false) {
			return command{op: op, query: strings.TrimSpace(query)}
		}
	case "lookup":
		if id, ok := m["id"].(string); ok && len(m) == 2 && tokenPattern.MatchString(id) {
			return command{op: op, messageID: id}
		}
	case "prepare":
		handle, _ := m["handle"].(string)
		text, _ := m["text"].(string)
		if len(m) == 3 && handlePattern.MatchString(handle) && len(text) <= 1500 && strings.TrimSpace(text) != "" && visible(text, true) {
			return command{op: op, handle: handle, text: text}
		}
	case "confirm":
		if token, _ := m["token"].(string); len(m) == 2 && tokenPattern.MatchString(token) {
			return command{op: op, token: token}
		}
	case "cancel":
		if len(m) == 1 {
			return command{op: op}
		}
	}
	return command{}
}

func randomHex(n int) string {
	data := make([]byte, n)
	rand.Read(data)
	return hex.EncodeToString(data)
}

type recipient struct {
	source, pn, lid types.JID
	name            string
	messageID       string // Nonempty only for a selection pinned to a single retained message.
}

func (p recipient) phone() string { return "+" + p.pn.User }

type draft struct {
	to          recipient
	token, text string
	expires     time.Time
}

// The live implementation uses the encrypted device store for directory
// lookups. Network verification and transmission only follow confirmation.
type delivery interface {
	resolve(context.Context, types.JID, string) (recipient, bool)
	verify(context.Context, recipient) bool
	send(context.Context, recipient, string) bool
}

type composer struct {
	*archive
	transport delivery
	link      context.Context
	enabled   bool
	handles   map[string]recipient
	preview   *draft
}

func (c *composer) reset() {
	c.preview = nil
	c.handles = nil
}

func (c *composer) linkChanged(link context.Context, enabled bool) {
	c.reset()
	c.link = link
	c.enabled = enabled && link != nil
}

func rejected(reason string) reply { return reply{Event: "send_error", Reason: reason} }

func (c *composer) execute(cmd command) reply {
	if cmd.op == "" {
		c.reset()
		return rejected("invalid")
	}
	if cmd.op == "cancel" {
		c.reset()
		return reply{Event: "cancelled"}
	}
	if c.link == nil || c.link.Err() != nil {
		c.linkChanged(nil, false)
		return rejected("offline")
	}
	if cmd.op == "allow_send" {
		c.reset()
		c.enabled = cmd.enabled
		return reply{Event: "send_permission", Enabled: &cmd.enabled}
	}
	if !c.enabled {
		return rejected("disabled")
	}
	switch cmd.op {
	case "lookup":
		c.reset()
		ctx, cancel := context.WithTimeout(c.link, 5*time.Second)
		defer cancel()
		p, ok := c.exact(ctx, cmd.messageID)
		if !ok || !c.current(ctx, p) || ctx.Err() != nil {
			return rejected("unavailable")
		}
		handle := randomHex(16)
		c.handles = map[string]recipient{handle: p}
		contacts := []contact{{Handle: handle, Name: p.name, Phone: p.phone()}}
		return reply{Event: "contacts", Contacts: &contacts}
	case "contacts":
		c.reset()
		contacts, err := c.search(cmd.query)
		if err != nil {
			c.reset()
			return rejected("unavailable")
		}
		return reply{Event: "contacts", Contacts: &contacts}
	case "prepare":
		p, ok := c.handles[cmd.handle]
		c.reset()
		if !ok || !c.current(c.link, p) {
			return rejected("unavailable")
		}
		c.preview = &draft{to: p, text: cmd.text, token: randomHex(32), expires: time.Now().UTC().Add(60 * time.Second)}
		return reply{Event: "preview", Token: c.preview.token, Name: p.name, Phone: p.phone(), Text: cmd.text, TTL: 60}
	case "confirm":
		d := c.preview
		c.reset() // Consume before any I/O, including on mismatch and timeout.
		if d == nil || time.Now().After(d.expires) || subtle.ConstantTimeCompare([]byte(cmd.token), []byte(d.token)) != 1 {
			return rejected("expired")
		}
		return c.confirm(d)
	}
	return rejected("invalid")
}

func (c *composer) confirm(d *draft) reply {
	ctx, cancel := context.WithTimeout(c.link, 20*time.Second)
	defer cancel()
	fingerprint := c.hash("attempt:" + d.to.phone() + "\x00" + d.text)
	var held bool
	if err := c.db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM attempts WHERE digest=? AND until_ts>?)", fingerprint, time.Now().Unix()).Scan(&held); err != nil {
		return rejected("unavailable")
	}
	if held {
		return rejected("duplicate")
	}
	if !c.current(ctx, d.to) || !c.transport.verify(ctx, d.to) || !c.current(ctx, d.to) || ctx.Err() != nil {
		return rejected("unavailable")
	}
	if time.Now().After(d.expires) {
		return rejected("expired")
	}
	// A keyed fingerprint survives a crash or a lost acknowledgement. Never
	// persist the plaintext, token, phone or a replayable outbox.

	now := time.Now()
	result, err := c.db.ExecContext(ctx, "INSERT INTO attempts(digest,until_ts) VALUES(?,?) ON CONFLICT(digest) DO UPDATE SET until_ts=excluded.until_ts WHERE until_ts<=?", fingerprint, now.Add(24*time.Hour).Unix(), now.Unix())
	if err != nil {
		return rejected("unavailable")
	}
	if n, err := result.RowsAffected(); err != nil || n != 1 {
		return rejected("duplicate")
	}
	if ctx.Err() != nil || time.Now().After(d.expires) {
		return rejected("expired")
	}
	if !c.transport.send(ctx, d.to, d.text) {
		return rejected("unknown")
	}
	// An acknowledged message can be intentionally repeated after two minutes.
	// If this update fails the conservative 24-hour hold stays in force.
	_, _ = c.db.Exec("UPDATE attempts SET until_ts=? WHERE digest=?", time.Now().Add(2*time.Minute).Unix(), fingerprint)
	return reply{Event: "sent"}
}
