// DotWhatsApp runs as a child of Dot Connect. Its only control channel is
// the private pair of pipes inherited from the app. No listener or logging.
package main

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

type request struct {
	allow    bool
	commands <-chan command
	Op       string `json:"op"`
	Key      []byte `json:"key"`
}
type event struct {
	link   context.Context
	Event  string `json:"event"`
	Code   string `json:"code,omitempty"`
	TTL    int    `json:"ttl,omitempty"`
	Reason string `json:"reason,omitempty"`
}

func fail(reason string) event { return event{Event: "error", Reason: reason} }

func main() {
	syscall.Umask(0077)
	// Do not display a QR on a terminal or accept command-line secrets.
	in, err := os.Stdin.Stat()
	out, e := os.Stdout.Stat()
	if err != nil || e != nil || len(os.Args) != 1 || in.Mode()&os.ModeNamedPipe == 0 || out.Mode()&os.ModeNamedPipe == 0 {
		return
	}
	enc := json.NewEncoder(os.Stdout)
	defer func() {
		if recover() != nil {
			_ = enc.Encode(fail("internal"))
		}
	}()
	home, err := os.UserHomeDir()
	if err != nil || !filepath.IsAbs(home) {
		_ = enc.Encode(fail("storage"))
		return
	}
	root := workspaceRoot(home)
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	store.SetOSInfo("Dot Connect", [3]uint32{1, 0, 0})
	worker(ctx, root, os.Stdin, enc)
}

func parse(line []byte) (request, error) {
	m := fields(line)
	op, _ := m["op"].(string)
	raw, _ := m["key"].(string)
	key, err := base64.StdEncoding.Strict().DecodeString(raw)
	allow, present := m["allow_send"].(bool)
	if err != nil || len(key) != 32 || len(raw) != 44 || (op != "pair" && op != "sync" && op != "unlink") || (len(m) != 2 && !(len(m) == 3 && present && op != "unlink")) {
		return request{}, invalid
	}
	return request{Op: op, Key: key, allow: allow}, nil
}

func worker(parent context.Context, root string, input io.Reader, enc *json.Encoder) {
	reader := bufio.NewReaderSize(input, 16384)
	line, err := reader.ReadSlice('\n')
	if err != nil {
		_ = enc.Encode(fail("invalid_request"))
		return
	}
	req, err := parse(line)
	clear(line)
	if err != nil {
		_ = enc.Encode(fail("invalid_request"))
		return
	}
	defer clear(req.Key)
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	// A bounded command pipe. EOF, overlong or unterminated input stops all work.
	commands := make(chan command)
	req.commands = commands
	go func() {
		defer cancel()
		for {
			raw, err := reader.ReadSlice('\n')
			if err != nil {
				return
			}
			cmd := parseCommand(raw)
			clear(raw)
			select {
			case commands <- cmd:
			case <-ctx.Done():
				return
			}
		}
	}()
	result := run(ctx, root, req, enc, connectWhatsApp)
	if result.Event != "" {
		_ = enc.Encode(result)
	}
}

type connectFn func(*whatsmeow.Client, context.Context) error

func run(ctx context.Context, root string, req request, enc *json.Encoder, connect connectFn) (result event) {
	ws, err := openWorkspace(root)
	if err == busy {
		return fail("busy")
	}
	if err != nil {
		return fail("storage")
	}
	defer ws.lock.Close()
	// Local removal must not require a working internet connection, a
	// decryptable database or logging in again. Revoke separately on phone.
	if req.Op == "unlink" {
		if ws.erase() != nil {
			return fail("storage")
		}
		return event{Event: "unlinked"}
	}
	var paired atomic.Bool
	cleanup := false
	defer func() {
		if result.Event == "unlinked" || (cleanup && !paired.Load()) {
			if ws.erase() != nil {
				result = fail("storage")
			}
		}
	}()
	session, err := ws.session(ctx, req.Key)
	if err != nil {
		return fail("storage")
	}
	defer session.Close()
	device, err := session.GetFirstDevice(ctx)
	if err != nil {
		return fail("storage")
	}
	pairing := req.Op == "pair"
	if pairing && device.ID != nil {
		return fail("already_paired")
	}
	if !pairing && device.ID == nil {
		return fail("not_paired")
	}
	cleanup = pairing
	if pairing {
		// Do not carry data over when linking a different personal account.
		if err := ws.eraseFiles("messages.db"); err != nil {
			return fail("storage")
		}
	}
	archive, err := ws.messages(req.Key)
	if err != nil {
		return fail("storage")
	}
	defer archive.db.Close()
	if !pairing {
		if archive.bind(device.ID.ToNonAD().String()) != nil {
			return fail("storage")
		}
		paired.Store(true)
	}
	if ctx.Err() != nil {
		return event{}
	}
	client := whatsmeow.NewClient(device, nil)
	client.InitialAutoReconnect = !pairing
	client.AutomaticMessageRerequestFromPhone = false
	client.EmitAppStateEventsOnFullSync = true
	client.UseRetryMessageStore = false
	client.PreRetryCallback = func(*events.Receipt, types.MessageID, int, *waE2E.Message) bool { return false }
	r := &receiver{client: client, archive: archive}
	return r.listen(ctx, pairing, &paired, enc, connect, req.commands, req.allow)
}

func (r *receiver) listen(parent context.Context, pairing bool, paired *atomic.Bool, enc *json.Encoder, connect connectFn, commands <-chan command, initialPermission bool) event {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	client := r.client
	client.BackgroundEventCtx = ctx
	changes := make(chan event, 16)
	notify := func(e event) {
		select {
		case changes <- e:
		case <-ctx.Done():
		}
	}
	composer := &composer{archive: r.archive, transport: whatsappDelivery{client}}
	// Cancel a live send's context immediately on disconnect, even if the
	// event loop is still awaiting the server acknowledgement.
	var mu sync.Mutex
	var endLink context.CancelFunc
	transition := func(change event) {
		mu.Lock()
		defer mu.Unlock()
		if endLink != nil {
			endLink()
		}
		if change.Event == "online" {
			change.link, endLink = context.WithCancel(ctx)
		}
		notify(change)
	}
	handler := client.AddEventHandler(func(in any) {
		defer func() {
			if recover() != nil {
				notify(fail("internal"))
			}
		}()
		if ctx.Err() != nil {
			return
		}
		switch evt := in.(type) {
		case *events.PairSuccess:
			if !pairing || evt.ID.IsEmpty() || r.bind(evt.ID.ToNonAD().String()) != nil {
				notify(fail("storage"))
				return
			}
			paired.Store(true)
			notify(event{Event: "paired"})
		case *events.Connected:
			transition(event{Event: "online"})
		case *events.Disconnected:
			transition(event{Event: "offline"})
		case *events.LoggedOut:
			transition(event{Event: "unlinked"})
		case *events.StreamReplaced:
			transition(fail("stream_replaced"))
		case *events.ClientOutdated:
			transition(fail("client_outdated"))
		case *events.TemporaryBan:
			transition(fail("temporary_limit"))
		case events.PermanentDisconnect:
			transition(fail("session_expired"))
		default:
			if paired.Load() && r.accept(ctx, evt) != nil && ctx.Err() == nil {
				notify(fail("storage"))
			}
		}
	})
	defer func() { cancel(); client.Disconnect(); client.RemoveEventHandler(handler) }()
	var qr <-chan whatsmeow.QRChannelItem
	if pairing {
		ch, err := client.GetQRChannel(ctx)
		if err != nil {
			return fail("pair_failed")
		}
		qr = ch
	}
	if connect(client, ctx) != nil {
		return fail("connection")
	}
	sweep := time.NewTicker(time.Hour)
	defer sweep.Stop()
	var expiry <-chan time.Time
	waiting := pairing
	for {
		select {
		case <-ctx.Done():
			return event{}
		case <-expiry:
			composer.reset()
			expiry = nil
		case cmd := <-commands:
			result := composer.execute(cmd)
			expiry = nil
			if composer.preview != nil {
				expiry = time.After(time.Until(composer.preview.expires))
			}
			if enc.Encode(result) != nil {
				return event{}
			}
		case <-sweep.C:
			if r.prune() != nil {
				return fail("storage")
			}
		case change := <-changes:
			if change.Event == "unlinked" || change.Event == "error" {
				return change
			}
			if change.Event == "paired" {
				waiting = false
				qr = nil
			}
			if waiting && change.Event == "online" {
				return fail("pair_failed")
			}
			if change.Event == "online" || change.Event == "offline" {
				composer.linkChanged(change.link, initialPermission)
				expiry = nil
				initialPermission = false
			}
			if enc.Encode(change) != nil {
				return event{}
			}
		case item, ok := <-qr:
			if !ok {
				qr = nil
				continue
			}
			switch item.Event {
			case whatsmeow.QRChannelEventCode:
				if !paired.Load() && enc.Encode(event{Event: "qr", Code: item.Code, TTL: int(item.Timeout / time.Second)}) != nil {
					return event{}
				}
			case "success":
				qr = nil // PairSuccess binds the archive before notifying Swift.
			case whatsmeow.QRChannelClientOutdated.Event:
				return fail("client_outdated")
			case "timeout":
				return fail("qr_expired")
			default:
				return fail("pair_failed")
			}
		}
	}
}
