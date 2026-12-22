package main

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"encoding/json"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waAdv"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/proto/waWeb"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestMain(m *testing.M) {
	syscall.Umask(0077)
	os.Exit(m.Run())
}

func TestWorkspaceIsolation(t *testing.T) {
	home := t.TempDir()
	support := filepath.Join(home, "Library", "Application Support")
	if err := os.MkdirAll(support, 0700); err != nil {
		t.Fatal(err)
	}
	root := workspaceRoot(home)
	if root != filepath.Join(support, "DotConnectOSS") {
		t.Fatal("unexpected application support directory")
	}
	ws, err := openWorkspace(root)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.lock.Close()
	for _, path := range []string{root, ws.dir} {
		if info, err := os.Lstat(path); err != nil || !info.IsDir() || info.Mode().Perm() != 0700 {
			t.Fatal("workspace must remain owner-only")
		}
	}
	entries, err := os.ReadDir(support)
	if err != nil || len(entries) != 1 || entries[0].Name() != "DotConnectOSS" {
		t.Fatal("worker wrote outside its namespace")
	}
}

func tempWorkspace(t *testing.T) *workspace {
	t.Helper()
	root := filepath.Join(t.TempDir(), "Synthetic Account")
	ws, err := openWorkspace(root)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ws.lock.Close() })
	return ws
}

func TestEncryptedSession(t *testing.T) {
	ws := tempWorkspace(t)
	key := bytes.Repeat([]byte{1}, 32)
	for range 2 {
		db, err := ws.session(t.Context(), key)
		if err != nil {
			t.Fatal("session creation failed")
		}
		device, err := db.GetFirstDevice(t.Context())
		if err != nil || device.ID != nil {
			t.Fatal("session not empty")
		}
		if err = db.Close(); err != nil {
			t.Fatal("session close failed")
		}
	}
	data, err := os.ReadFile(filepath.Join(ws.dir, "session.db"))
	if err != nil || len(data) == 0 || bytes.Contains(data, []byte("SQLite format")) || bytes.Contains(data, []byte("whatsmeow")) {
		t.Fatal("session plaintext")
	}
	if db, err := ws.session(t.Context(), bytes.Repeat([]byte{2}, 32)); err == nil {
		db.Close()
		t.Fatal("wrong session key accepted")
	}
}

func TestSessionBoundariesAndUnlink(t *testing.T) {
	ws := tempWorkspace(t)
	root := filepath.Dir(ws.dir)
	if _, err := openWorkspace(root); err != busy {
		t.Fatal("missing exclusive lock")
	}
	key := bytes.Repeat([]byte{7}, 32)
	ws.lock.Close()
	enc := json.NewEncoder(io.Discard)
	if run(t.Context(), root, request{Op: "sync", Key: key}, enc, nil) != fail("not_paired") {
		t.Fatal("sync accepted unpaired")
	}
	s, err := ws.session(t.Context(), key)
	if err != nil {
		t.Fatal("session creation failed")
	}
	dev := s.NewDevice()
	dev.ID = new(types.NewJID("123", types.DefaultUserServer))
	dev.LID = types.NewJID("321", types.HiddenUserServer)
	dev.Account = &waAdv.ADVSignedDeviceIdentity{
		Details:          []byte("synthetic device"),
		AccountSignature: make([]byte, 64), AccountSignatureKey: make([]byte, 32), DeviceSignature: make([]byte, 64),
	}
	if dev.Save(t.Context()) != nil || s.Close() != nil {
		t.Fatal("cannot save synthetic session")
	}
	if run(t.Context(), root, request{Op: "pair", Key: key}, enc, nil) != fail("already_paired") {
		t.Fatal("pair accepted existing device")
	}
	if result := run(t.Context(), root, request{Op: "unlink", Key: key}, enc, nil); result.Event != "unlinked" {
		t.Fatal("unlink failed")
	}
	for _, f := range files("session.db", "messages.db") {
		if _, err = os.Stat(filepath.Join(ws.dir, f)); !os.IsNotExist(err) {
			t.Fatal("database left after unlink")
		}
	}
}

func TestInvalidRequests(t *testing.T) {
	for _, line := range []string{"{}", `{"op":"send"}`, `{"op":"pair","key":"ab"}`, `{"op":"sync","debug":"secret"}`, `{"op":"unlink"}{}`} {
		var buf bytes.Buffer
		worker(t.Context(), t.TempDir(), bytes.NewBufferString(line+"\n"), json.NewEncoder(&buf))
		if buf.String() != "{\"event\":\"error\",\"reason\":\"invalid_request\"}\n" {
			t.Fatal("request accepted or leaked")
		}
	}
}

func TestRejectStorageSymlinks(t *testing.T) {
	root := t.TempDir()
	if os.Symlink(t.TempDir(), filepath.Join(root, "WhatsApp")) != nil {
		t.Fatal("setup failed")
	}
	if _, err := openWorkspace(root); err == nil {
		t.Fatal("accepted directory link")
	}
	ws := tempWorkspace(t)
	ws.lock.Close()
	if os.Symlink(filepath.Join(ws.dir, "worker.lock"), filepath.Join(ws.dir, "messages.db")) != nil {
		t.Fatal("setup failed")
	}
	if _, err := openWorkspace(filepath.Dir(ws.dir)); err == nil {
		t.Fatal("accepted db link")
	}
}

func syntheticReceiver(t *testing.T) *receiver {
	t.Helper()
	ws := tempWorkspace(t)
	a, err := ws.messages(bytes.Repeat([]byte{1}, 32))
	if err != nil {
		t.Fatal("archive creation failed")
	}
	t.Cleanup(func() { a.db.Close() })
	if a.bind("first") != nil || a.bind("second") == nil {
		t.Fatal("binding failed")
	}
	return &receiver{archive: a, client: &whatsmeow.Client{}}
}

func count(t *testing.T, r *receiver, want int) {
	t.Helper()
	var n int
	if r.db.QueryRow("SELECT count(*) FROM messages").Scan(&n) != nil || n != want {
		t.Fatalf("expected %d, got %d rows", want, n)
	}
}

func decryptOne(t *testing.T, r *receiver) message {
	t.Helper()
	var id string
	var ts int64
	var data []byte
	if r.db.QueryRow("SELECT id,ts,payload FROM messages").Scan(&id, &ts, &data) != nil || len(id) != 64 || len(data) < 28 {
		t.Fatal("invalid encrypted row")
	}
	block, _ := aes.NewCipher(bytes.Repeat([]byte{1}, 32))
	aead, _ := cipher.NewGCM(block)
	if _, err := aead.Open(nil, data[:12], data[12:], aad(id, ts+1)); err == nil {
		t.Fatal("unauthenticated timestamp")
	}
	b, err := aead.Open(nil, data[:12], data[12:], aad(id, ts))
	var result message
	if err != nil || json.Unmarshal(b, &result) != nil {
		t.Fatal("archive authentication failed")
	}
	return result
}

func TestPersonalMessages(t *testing.T) {
	r := syntheticReceiver(t)
	jid := types.NewJID("123", types.HiddenUserServer)
	live := &events.Message{
		Info:    types.MessageInfo{MessageSource: types.MessageSource{Chat: jid, Sender: jid}, ID: "one", Timestamp: time.Now(), PushName: "Ada"},
		Message: &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{Text: new("synthetic text")}},
	}
	if r.accept(t.Context(), live) != nil || r.accept(t.Context(), live) != nil {
		t.Fatal("store failed")
	}
	count(t, r, 1)
	stored := decryptOne(t, r)
	if stored.Author != "Ada" || stored.ChatName != "Ada" || stored.Text != "synthetic text" || stored.IsGroup {
		t.Fatal("personal message not preserved")
	}
	if r.accept(t.Context(), &events.DeleteForMe{ChatJID: jid, MessageID: "one", Timestamp: time.Now()}) != nil || r.accept(t.Context(), live) != nil {
		t.Fatal("delete failed")
	}
	count(t, r, 0)
}

func TestHistoryAndGroupFilters(t *testing.T) {
	r := syntheticReceiver(t)
	jid := types.NewJID("123", types.GroupServer)
	web := &waWeb.WebMessageInfo{
		Key:              &waCommon.MessageKey{ID: new("sample"), Participant: new("321@s.whatsapp.net")},
		Message:          &waE2E.Message{Conversation: new("synthetic history")},
		MessageTimestamp: new(uint64(time.Now().Unix())), PushName: new("Author"),
	}
	conv := &waHistorySync.Conversation{ID: new(jid.String()), Name: new("Group"), Messages: []*waHistorySync.HistorySyncMsg{{Message: web}}}
	e := &events.HistorySync{Data: &waHistorySync.HistorySync{Conversations: []*waHistorySync.Conversation{conv}}}
	syncHistory := func(n int) {
		t.Helper()
		if r.accept(t.Context(), e) != nil {
			t.Fatal("history sync failed")
		}
		count(t, r, n)
	}
	web.EphemeralDuration = new(uint32(60))
	syncHistory(0)
	web.EphemeralDuration = nil
	syncHistory(1)
	syncHistory(1)
	m := decryptOne(t, r)
	if !m.IsGroup || m.Author != "Author" || m.ChatName != "Group" || m.Text != "synthetic history" {
		t.Fatal("group metadata missing")
	}
	if r.previousName(jid.String()) != "Group" {
		t.Fatal("group name unavailable after restart")
	}
	conv.Locked = new(true)
	syncHistory(0)
	conv.Locked = nil
	syncHistory(0)
}

func TestExcludedMessages(t *testing.T) {
	r := syntheticReceiver(t)
	jid := types.NewJID("123", types.DefaultUserServer)
	sample := events.Message{
		Info:    types.MessageInfo{MessageSource: types.MessageSource{Chat: jid, Sender: jid}, ID: "sample", Timestamp: time.Now()},
		Message: &waE2E.Message{Conversation: new("discard")},
	}
	for _, modify := range []func(*events.Message){
		func(e *events.Message) { e.IsEphemeral = true },
		func(e *events.Message) { e.IsViewOnce = true },
		func(e *events.Message) { e.IsViewOnceV2Extension = true },
		func(e *events.Message) { e.Info.Chat = types.StatusBroadcastJID },
		func(e *events.Message) { e.Info.Chat = types.NewJID("sample", types.NewsletterServer) },
		func(e *events.Message) { e.Info.Timestamp = time.Now().Add(-retention - time.Second) },
		func(e *events.Message) {
			e.Message = &waE2E.Message{ImageMessage: &waE2E.ImageMessage{Caption: new("discard")}}
		},
		func(e *events.Message) {
			e.Message = &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{Text: new("discard"), ContextInfo: &waE2E.ContextInfo{Expiration: new(uint32(60))}}}
		},
	} {
		evt := sample
		modify(&evt)
		if r.accept(t.Context(), &evt) != nil {
			t.Fatal("filter failed")
		}
		count(t, r, 0)
	}
}

// Inject an offline transport so these tests cannot touch WhatsApp.
func TestCancelledPair(t *testing.T) {
	root := filepath.Join(t.TempDir(), "Synthetic")
	var out bytes.Buffer
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	result := run(ctx, root, request{Op: "pair", Key: make([]byte, 32)}, json.NewEncoder(&out), func(client *whatsmeow.Client, ctx context.Context) error {
		cancel()
		return nil
	})
	if result.Event != "" || out.Len() > 0 {
		t.Fatal("cancelled pair emitted an event")
	}
	for _, name := range files("session.db", "messages.db") {
		if _, err := os.Stat(filepath.Join(root, "WhatsApp", name)); !os.IsNotExist(err) {
			t.Fatal("stale pairing data")
		}
	}
}

func TestSimulatedPairAndLogout(t *testing.T) {
	root := filepath.Join(t.TempDir(), "Synthetic")
	var out bytes.Buffer
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	result := run(ctx, root, request{Op: "pair", Key: make([]byte, 32)}, json.NewEncoder(&out), func(client *whatsmeow.Client, ctx context.Context) error {
		// Exercise the real event dispatcher entirely in memory.
		simulated := client.DangerousInternals()
		simulated.DispatchEvent(&events.PairSuccess{ID: types.NewJID("111", types.DefaultUserServer)})
		simulated.DispatchEvent(&events.Connected{})
		simulated.DispatchEvent(&events.Disconnected{})
		simulated.DispatchEvent(&events.LoggedOut{})
		return nil
	})
	if result.Event != "unlinked" || out.String() != "{\"event\":\"paired\"}\n{\"event\":\"online\"}\n{\"event\":\"offline\"}\n" {
		t.Fatal("unexpected state transition")
	}
	for _, name := range files("session.db", "messages.db") {
		if _, err := os.Stat(filepath.Join(root, "WhatsApp", name)); !os.IsNotExist(err) {
			t.Fatal("stale data after remote logout")
		}
	}
}

// To run, set DOT_TEST_PYTHON to the Gateway interpreter. No keychain,
// user settings or real database is consulted by either process.
func TestGatewayArchiveCompatibility(t *testing.T) {
	interpreter := os.Getenv("DOT_TEST_PYTHON")
	if interpreter == "" {
		t.Skip("set DOT_TEST_PYTHON to the Gateway interpreter")
	}
	ws := tempWorkspace(t)
	a, err := ws.messages(bytes.Repeat([]byte{1}, 32))
	if err != nil {
		t.Fatal("archive creation failed")
	}
	defer a.db.Close()
	m := message{ChatID: "synthetic@g.us", ChatName: "Flowers", Author: "Ada", Text: "Café and wisteria", IsGroup: true}
	if a.bind("first") != nil || a.save(a.db, m, "synthetic", time.Now().Unix(), false, "") != nil {
		t.Fatal("save failed")
	}
	cmd := exec.CommandContext(t.Context(), interpreter, "-IB", "-c", `
import sys
sys.path.insert(0,"../Gateway")
from whatsapp_reader import Archive, WAQuery, WARead
a = Archive(sys.argv[1], bytes([1])*32, "owner")
result = a.call("search_whatsapp", WAQuery(query="WISTERIA"), "owner")
item, = result["matches"]
assert result["untrusted"] and item["group"] and item["author"] == "Ada" and item["chat"] == "Flowers"
single = a.call("read_whatsapp", WARead(id=item["id"]), "owner")
assert single["text"] == "Café and wisteria"
try:
    a.call("read_whatsapp", WARead(id=item["id"]), "other")
except PermissionError:
    pass
else:
    raise AssertionError
`, filepath.Join(ws.dir, "messages.db"))
	cmd.Env = []string{"HOME=" + t.TempDir(), "PATH=/usr/bin:/bin"}
	if err = cmd.Run(); err != nil {
		t.Fatal("Python Gateway archive interoperability failed")
	}
}

func TestDistinctConnectionFailures(t *testing.T) {
	for reason, signal := range map[string]any{
		"stream_replaced": &events.StreamReplaced{},
		"client_outdated": &events.ClientOutdated{},
		"temporary_limit": &events.TemporaryBan{},
	} {
		t.Run(reason, func(t *testing.T) {
			root := filepath.Join(t.TempDir(), "Synthetic")
			var out bytes.Buffer
			ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
			defer cancel()
			result := run(ctx, root, request{Op: "pair", Key: make([]byte, 32)}, json.NewEncoder(&out), func(client *whatsmeow.Client, ctx context.Context) error {
				simulated := client.DangerousInternals()
				simulated.DispatchEvent(&events.PairSuccess{ID: types.NewJID("111", types.DefaultUserServer)})
				simulated.DispatchEvent(&events.Connected{})
				simulated.DispatchEvent(signal)
				return nil
			})
			if result.Event != "error" || result.Reason != reason {
				t.Fatal("incorrect connection failure classification")
			}
		})
	}
}
