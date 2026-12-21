package main

import (
	"cmp"
	"context"
	"encoding/json"
	"regexp"
	"strings"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
)

var phonePattern = regexp.MustCompile("^[1-9][0-9]{6,14}$")
var lidPattern = regexp.MustCompile("^[1-9][0-9]{0,19}$")

func personal(jid types.JID) bool {
	if jid != types.NewJID(jid.User, jid.Server) || jid.IsBot() {
		return false
	}
	return jid.Server == types.DefaultUserServer && phonePattern.MatchString(jid.User) ||
		jid.Server == types.HiddenUserServer && lidPattern.MatchString(jid.User)
}

func (c *composer) source(ctx context.Context, id, chat string, ts int64, payload []byte) (recipient, bool) {
	plain, err := c.aead.Open(nil, nil, payload, aad(id, ts))
	if err != nil {
		return recipient{}, false
	}
	defer clear(plain)
	var m message
	if json.Unmarshal(plain, &m) != nil || m.IsGroup || chat != c.hash("chat:"+m.ChatID) {
		return recipient{}, false
	}
	jid, err := types.ParseJID(m.ChatID)
	if err != nil || jid.String() != m.ChatID || !personal(jid) {
		return recipient{}, false
	}
	return c.transport.resolve(ctx, jid, m.ChatName)
}

func (c *composer) search(query string) ([]contact, error) {
	ctx, cancel := context.WithTimeout(c.link, 5*time.Second)
	defer cancel()
	// Only the most recent authenticated text in each retained chat is
	// needed. Never search WhatsApp globally or import an address book.
	rows, err := c.db.QueryContext(ctx, `
 SELECT m.id,m.chat,m.ts,m.payload FROM messages m
 WHERE m.ts>=? AND length(m.payload)<=1048576
 AND NOT EXISTS (SELECT 1 FROM blocked b WHERE b.chat=m.chat)
 AND m.rowid=(SELECT x.rowid FROM messages x WHERE x.chat=m.chat ORDER BY x.ts DESC LIMIT 1)
 ORDER BY m.ts DESC,m.id DESC`, time.Now().Add(-retention).Unix())
	if err != nil {
		return nil, invalid
	}
	defer rows.Close()
	seen := map[string]bool{}
	matches := make([]contact, 0, 8)
	c.handles = make(map[string]recipient)
	query = strings.ToLower(query)
	for rows.Next() {
		var id, chat string
		var ts int64
		var payload []byte
		if rows.Scan(&id, &chat, &ts, &payload) != nil {
			return nil, invalid
		}
		p, ok := c.source(ctx, id, chat, ts, payload)
		if !ok || seen[p.phone()] || !(strings.Contains(strings.ToLower(p.name), query) || strings.Contains(p.phone(), query)) {
			continue
		}
		seen[p.phone()] = true
		handle := randomHex(16)
		c.handles[handle] = p
		matches = append(matches, contact{Handle: handle, Name: p.name, Phone: p.phone()})
		if len(matches) == 8 {
			break
		}
	}
	if rows.Close() != nil || rows.Err() != nil {
		return nil, invalid
	}
	// A lock or disappearing-mode action may use the other identifier.
	eligible := matches[:0]
	for _, entry := range matches {
		if c.current(ctx, c.handles[entry.Handle]) {
			eligible = append(eligible, entry)
		} else {
			delete(c.handles, entry.Handle)
		}
	}
	return eligible, ctx.Err()
}

// Resolve an exact encrypted archive row, never a caller-provided address,
// partial name or chat alias. Missing, stale or corrupt rows have no fallback.
func (c *composer) exact(ctx context.Context, id string) (recipient, bool) {
	if !tokenPattern.MatchString(id) {
		return recipient{}, false
	}
	var chat string
	var ts int64
	var payload []byte
	row := c.db.QueryRowContext(ctx, `
 SELECT chat,ts,payload FROM messages
 WHERE id=? AND ts>=? AND length(payload)<=1048576`, id, time.Now().Add(-retention).Unix())
	if row.Scan(&chat, &ts, &payload) != nil {
		return recipient{}, false
	}
	p, ok := c.source(ctx, id, chat, ts, payload)
	if !ok {
		return recipient{}, false
	}
	p.messageID = id
	return p, true
}

func (c *composer) current(ctx context.Context, p recipient) bool {
	// A later message in this chat cannot replace a deleted selection.
	if p.messageID != "" {
		if origin, ok := c.exact(ctx, p.messageID); !ok || origin != p {
			return false
		}
		p.messageID = ""
	}
	var id, chat string
	var ts int64
	var payload []byte
	row := c.db.QueryRowContext(ctx, `
 SELECT id,chat,ts,payload FROM messages
 WHERE chat=? AND ts>=? AND length(payload)<=1048576
 AND NOT EXISTS (SELECT 1 FROM blocked WHERE chat IN (?,?))
 ORDER BY ts DESC LIMIT 1`, c.hash("chat:"+p.source.String()), time.Now().Add(-retention).Unix(), c.hash("chat:"+p.pn.String()), c.hash("chat:"+p.lid.String()))
	if row.Scan(&id, &chat, &ts, &payload) != nil {
		return false
	}
	now, ok := c.source(ctx, id, chat, ts, payload)
	return ok && now == p
}

type whatsappDelivery struct{ client *whatsmeow.Client }

// Resolve only bidirectional local mappings. A numeric LID is not a phone
// number. A new mapping or display name invalidates the entire preview.
func (w whatsappDelivery) resolve(ctx context.Context, jid types.JID, archiveName string) (recipient, bool) {
	store := w.client.Store
	if store == nil || store.LIDs == nil || store.Contacts == nil || !personal(jid) {
		return recipient{}, false
	}
	pn := jid
	var err error
	if jid.Server == types.HiddenUserServer {
		pn, err = store.LIDs.GetPNForLID(ctx, jid)
		if err != nil || pn.Server != types.DefaultUserServer || !personal(pn) {
			return recipient{}, false
		}
	}
	lid, err := store.LIDs.GetLIDForPN(ctx, pn)
	if err != nil || lid.Server != types.HiddenUserServer || !personal(lid) || (jid != pn && jid != lid) {
		return recipient{}, false
	}
	back, err := store.LIDs.GetPNForLID(ctx, lid)
	if err != nil || back != pn {
		return recipient{}, false
	}
	phoneContact, err := store.Contacts.GetContact(ctx, pn)
	if err != nil {
		return recipient{}, false
	}
	lidContact, err := store.Contacts.GetContact(ctx, lid)
	if err != nil {
		return recipient{}, false
	}
	name := strings.TrimSpace(cmp.Or(phoneContact.FullName, lidContact.FullName, phoneContact.FirstName, lidContact.FirstName, phoneContact.BusinessName, lidContact.BusinessName, archiveName))
	if name == "" || strings.Contains(name, "@") || !visible(name, false) || len(name) > 120 {
		name = "WhatsApp contact"
	}
	return recipient{source: jid, pn: pn, lid: lid, name: name}, true
}

func (w whatsappDelivery) verify(ctx context.Context, p recipient) bool {
	if !w.client.IsConnected() || !w.client.IsLoggedIn() {
		return false
	}
	users, err := w.client.GetUserInfo(ctx, []types.JID{p.pn})
	current, ok := users[p.pn]
	return err == nil && ok && current.LID == p.lid
}

func (w whatsappDelivery) send(ctx context.Context, p recipient, text string) bool {
	if ctx.Err() != nil || !w.client.IsConnected() || !w.client.IsLoggedIn() {
		return false
	}
	// Pin the reviewed LID instead of asking the library to re-resolve a phone.
	result, err := w.client.SendMessage(ctx, p.lid, &waE2E.Message{Conversation: &text}, whatsmeow.SendRequestExtra{Timeout: 18 * time.Second})
	return err == nil && result.ID != "" && result.Chat == p.lid && !result.Timestamp.IsZero()
}
