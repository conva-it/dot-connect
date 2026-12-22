package main

import (
	"context"
	"io"
	"net/http"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/store"
)

// Read only the public revision through the SDK. No session, credentials,
// cookies, redirects or disk cache. Limit the decompressed response as well.
type revisionTransport struct{ base http.RoundTripper }

func (t revisionTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	if req.URL.Scheme != "https" || req.URL.Host != "web.whatsapp.com" ||
		req.URL.User != nil || req.URL.RawQuery != "" || (req.URL.Path != "" && req.URL.Path != "/") ||
		req.Method != http.MethodGet || req.Body != nil || req.Header.Get("Authorization") != "" || req.Header.Get("Cookie") != "" {
		return nil, http.ErrNotSupported
	}
	resp, err := t.base.RoundTrip(req)
	if err != nil {
		return nil, err
	}
	resp.Body = struct {
		io.Reader
		io.Closer
	}{io.LimitReader(resp.Body, 2<<20), resp.Body}
	return resp, nil
}

func currentRevision(ctx context.Context, base http.RoundTripper, bundled store.WAVersionContainer) store.WAVersionContainer {
	client := &http.Client{
		Timeout:       5 * time.Second,
		Transport:     revisionTransport{base},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	v, err := whatsmeow.GetLatestVersion(ctx, client)
	if err == nil && v != nil && v[0] == bundled[0] && v[1] == bundled[1] && bundled.LessThan(*v) {
		return *v
	}
	return bundled
}

// One client per process. Configure it before the first handshake. Keep
// the last verified Web revision available if the public page is offline.
func connectWhatsApp(client *whatsmeow.Client, ctx context.Context) error {
	bundled := store.GetWAVersion()
	verified := store.WAVersionContainer{2, 3000, 1060335875}
	if bundled.LessThan(verified) {
		bundled = verified
	}
	store.SetWAVersion(currentRevision(ctx, http.DefaultTransport, bundled))
	if ctx.Err() != nil {
		return ctx.Err()
	}
	return client.ConnectContext(ctx)
}
