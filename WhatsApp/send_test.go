package main

import (
	"context"
	"encoding/json"
	"io"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

var testPN = types.NewJID("12025550129", types.DefaultUserServer)
var testLID = types.NewJID("123456789012345", types.HiddenUserServer)

type syntheticDirectory struct {
	*store.NoopStore
	pn, lid types.JID
	name    string
}

func (s *syntheticDirectory) GetPNForLID(context.Context, types.JID) (types.JID, error) {
	return s.pn, nil
}
func (s *syntheticDirectory) GetLIDForPN(context.Context, types.JID) (types.JID, error) {
	return s.lid, nil
}
func (s *syntheticDirectory) GetContact(context.Context, types.JID) (types.ContactInfo, error) {
	return types.ContactInfo{FullName: s.name}, nil
}

type fakeDelivery struct {
	whatsappDelivery
	dir           *syntheticDirectory
	valid, ack    bool
	calls, checks int
	text          string
	to            recipient
}

func (f *fakeDelivery) verify(context.Context, recipient) bool { f.checks++; return f.valid }
func (f *fakeDelivery) send(_ context.Context, to recipient, text string) bool {
	f.calls++
	f.to = to
	f.text = text
	return f.ack
}

func draftTest(t *testing.T) (*composer, *fakeDelivery) {
	t.Helper()
	r := syntheticReceiver(t)
	dir := &syntheticDirectory{NoopStore: &store.NoopStore{}, pn: testPN, lid: testLID, name: "Ada"}
	r.client = &whatsmeow.Client{Store: &store.Device{LIDs: dir, Contacts: dir}}
	f := &fakeDelivery{whatsappDelivery: whatsappDelivery{r.client}, dir: dir, valid: true, ack: true}
	for i, jid := range []types.JID{testPN, testLID, types.NewJID("123", types.GroupServer), types.StatusBroadcastJID, types.NewJID("123", types.NewsletterServer)} {
		if err := r.save(r.db, message{ChatID: jid.String(), ChatName: "Ada", Text: "synthetic"}, "sample", time.Now().Unix()+int64(i), false, ""); err != nil {
			t.Fatal("setup failed")
		}
	}
	return &composer{archive: r.archive, link: t.Context(), transport: f}, f
}

func issue(c *composer, input any) reply {
	data, _ := json.Marshal(input)
	return c.execute(parseCommand(data))
}

func authorize(t *testing.T, c *composer) {
	t.Helper()
	if res := issue(c, map[string]any{"op": "allow_send", "enabled": true}); res.Event != "send_permission" || res.Enabled == nil || !*res.Enabled {
		t.Fatal("enable denied")
	}
}

func prepare(t *testing.T, c *composer) string {
	t.Helper()
	res := issue(c, map[string]string{"op": "contacts", "query": "ad"})
	if res.Event != "contacts" || res.Contacts == nil || len(*res.Contacts) != 1 {
		t.Fatal("not exactly one eligible direct contact")
	}
	person := (*res.Contacts)[0]
	if person.Name != "Ada" || person.Phone != "+"+testPN.User || !handlePattern.MatchString(person.Handle) {
		t.Fatal("bad contact")
	}
	res = issue(c, map[string]string{"op": "prepare", "handle": person.Handle, "text": "Test\nCafé is ready."})
	if res.Event != "preview" || res.Name != person.Name || res.Phone != person.Phone || res.Text != "Test\nCafé is ready." || !tokenPattern.MatchString(res.Token) || res.TTL != 60 {
		t.Fatal("invalid preview")
	}
	return res.Token
}

func confirm(c *composer, token string) reply {
	return issue(c, map[string]string{"op": "confirm", "token": token})
}

func TestSendPermissionAndExactConfirmation(t *testing.T) {
	c, f := draftTest(t)
	if c.execute(command{op: "contacts"}).Reason != "disabled" {
		t.Fatal("write default enabled")
	}
	authorize(t, c)
	token := prepare(t, c)
	if f.checks != 0 || f.calls != 0 {
		t.Fatal("premature network action")
	}
	if confirm(c, token).Event != "sent" || f.calls != 1 || f.to.pn != testPN || f.to.lid != testLID || f.text != "Test\nCafé is ready." {
		t.Fatal("unexpected submission")
	}
	if confirm(c, token).Reason != "expired" || confirm(c, prepare(t, c)).Reason != "duplicate" || f.calls != 1 {
		t.Fatal("duplicate sent")
	}
}

func TestSendDeniedAfterChange(t *testing.T) {
	for _, test := range []string{"expiry", "token", "cancel", "revoke", "disconnect", "mapping", "identity", "lock", "name", "deleted"} {
		t.Run(test, func(t *testing.T) {
			c, f := draftTest(t)
			authorize(t, c)
			token := prepare(t, c)
			switch test {
			case "expiry":
				c.preview.expires = time.Now().Add(-1 * time.Second)
			case "token":
				confirm(c, strings.Repeat("a", 64))
			case "cancel":
				c.execute(command{op: "cancel"})
			case "revoke":
				c.execute(command{op: "allow_send", enabled: false})
			case "disconnect":
				c.linkChanged(nil, false)
				c.linkChanged(t.Context(), true)
			case "mapping":
				f.dir.pn = types.NewJID("12025550100", types.DefaultUserServer)
			case "identity":
				f.valid = false
			case "name":
				f.dir.name = "Another"
			case "lock":
				if _, err := c.db.Exec("INSERT INTO blocked VALUES(?,?)", c.hash("chat:"+testPN.String()), "locked"); err != nil {
					t.Fatal("setup failed")
				}
			case "deleted":
				if _, err := c.db.Exec("DELETE FROM messages"); err != nil {
					t.Fatal("setup failed")
				}
			}
			if confirm(c, token).Event != "send_error" || f.calls != 0 || c.preview != nil {
				t.Fatal("send after state change")
			}
		})
	}
}

func TestUnknownHeldAcrossRestart(t *testing.T) {
	c, f := draftTest(t)
	f.ack = false
	authorize(t, c)
	if confirm(c, prepare(t, c)).Reason != "unknown" {
		t.Fatal("unexpected send outcome")
	}
	var until int64
	if c.db.QueryRow("SELECT until_ts FROM attempts").Scan(&until) != nil || until < time.Now().Add(23*time.Hour).Unix() {
		t.Fatal("hold absent")
	}
	restarted := &composer{archive: c.archive, link: t.Context(), transport: f}
	authorize(t, restarted)
	if confirm(restarted, prepare(t, restarted)).Reason != "duplicate" || f.calls != 1 || f.checks != 1 {
		t.Fatal("uncertain delivery repeated")
	}
}

func TestSendStrictProtocol(t *testing.T) {
	for _, raw := range []string{
		`{"op":"allow_send","enabled":true,"enabled":false}`,
		`{"op":"allow_send","enabled":"true"}`,
		`{"Op":"cancel"}`, `{"op":"cancel"}{}`, `{"op":"cancel","token":"a"}`,
		`{"op":"contacts","query":null}`, `{"op":"send"}`,
		`{"op":"prepare","handle":"12025550129@s.whatsapp.net","text":"wrong"}`,
		`{"op":"prepare","handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","text":"x\u202Ey"}`,
		`{"op":"prepare","handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","text":"x\u0000y"}`,
		`{"op":"prepare","handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","text":"` + strings.Repeat("a", 1501) + `"}`,
		`{"op":"confirm","token":"` + strings.Repeat("a", 64) + `","text":"replacement"}`,
	} {
		if parseCommand([]byte(raw)).op != "" {
			t.Fatal("malformed command accepted")
		}
	}
}

func TestUnresolvedIdentityAndUnsafeName(t *testing.T) {
	_, f := draftTest(t)
	f.dir.name = "Alice\u202Eevil"
	if p, ok := f.resolve(t.Context(), testLID, "Ada"); !ok || p.name != "WhatsApp contact" {
		t.Fatal("unsafe name")
	}
	f.dir.lid = types.EmptyJID
	if _, ok := f.resolve(t.Context(), testPN, "Ada"); ok {
		t.Fatal("missing LID accepted")
	}
	f.dir.lid = testLID
	f.dir.pn = types.EmptyJID
	if _, ok := f.resolve(t.Context(), testLID, "Ada"); ok {
		t.Fatal("missing phone accepted")
	}
}

func TestRunningWorkerPermissionIPC(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 4*time.Second)
	defer cancel()
	root := filepath.Join(t.TempDir(), "Synthetic")
	reader, writer := io.Pipe()
	defer reader.Close()
	decoder := json.NewDecoder(reader)
	commands := make(chan command)
	done := make(chan event, 1)
	go func() {
		defer writer.Close()
		req := request{Op: "pair", Key: make([]byte, 32), commands: commands}
		done <- run(ctx, root, req, json.NewEncoder(writer), func(client *whatsmeow.Client, _ context.Context) error {
			simulated := client.DangerousInternals()
			simulated.DispatchEvent(&events.PairSuccess{ID: testPN})
			simulated.DispatchEvent(&events.Connected{})
			return nil
		})
	}()
	receive := func(event string) reply {
		t.Helper()
		var response reply
		if decoder.Decode(&response) != nil || response.Event != event {
			t.Fatal("unexpected response on control pipe")
		}
		return response
	}
	submit := func(jsonLine string) {
		t.Helper()
		select {
		case commands <- parseCommand([]byte(jsonLine)):
		case <-ctx.Done():
			t.Fatal("worker timeout")
		}
	}
	receive("paired")
	receive("online")
	submit(`{"op":"contacts","query":""}`)
	if receive("send_error").Reason != "disabled" {
		t.Fatal("default permission")
	}
	submit(`{"op":"allow_send","enabled":true}`)
	if on := receive("send_permission").Enabled; on == nil || !*on {
		t.Fatal("permission grant failed")
	}
	submit(`{"op":"contacts","query":""}`)
	if list := receive("contacts").Contacts; list == nil || len(*list) != 0 {
		t.Fatal("expected empty directory")
	}
	submit(`{"op":"allow_send","enabled":false}`)
	if on := receive("send_permission").Enabled; on == nil || *on {
		t.Fatal("permission revocation failed")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("worker did not stop")
	}
}

func TestChatRestrictionCoversBothIdentifiers(t *testing.T) {
	r := syntheticReceiver(t)
	dir := &syntheticDirectory{NoopStore: &store.NoopStore{}, pn: testPN, lid: testLID, name: "Ada"}
	r.client.Store = &store.Device{LIDs: dir, Contacts: dir}
	record := func(jid types.JID) {
		t.Helper()
		msg := &events.Message{
			Info:    types.MessageInfo{MessageSource: types.MessageSource{Chat: jid}, ID: "sample", Timestamp: time.Now()},
			Message: &waE2E.Message{Conversation: new("synthetic message")},
		}
		if err := r.accept(t.Context(), msg); err != nil {
			t.Fatal("message handling failed")
		}
	}
	restrict := func(jid types.JID, reason string, blocked bool) {
		t.Helper()
		if err := r.restrict(t.Context(), jid, reason, blocked); err != nil {
			t.Fatal("restriction failed")
		}
	}
	record(testPN)
	record(testLID)
	count(t, r, 2)
	restrict(testPN, "locked", true)
	count(t, r, 0)
	restrict(testLID, "temporary", true)
	restrict(testPN, "locked", false)
	record(testLID)
	record(testPN)
	count(t, r, 0)
	restrict(testLID, "temporary", false)
	record(testPN)
	count(t, r, 1)
	// Learn the link only after the lock event.
	dir.lid = types.EmptyJID
	restrict(testPN, "locked", true)
	dir.lid = testLID
	record(testLID)
	count(t, r, 0)
	restrict(testPN, "locked", false)
	record(testLID)
	count(t, r, 1)
	if err := r.accept(t.Context(), &events.DeleteForMe{ChatJID: testPN, MessageID: "sample", Timestamp: time.Now()}); err != nil {
		t.Fatal("delete failed")
	}
	record(testLID)
	count(t, r, 0)
}
