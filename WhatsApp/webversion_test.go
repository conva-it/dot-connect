package main

import (
	"io"
	"net/http"
	"strings"
	"testing"

	"go.mau.fi/whatsmeow/store"
)

type fakeRevision func(*http.Request) (*http.Response, error)

func (f fakeRevision) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

func TestWebRevision(t *testing.T) {
	for name, tc := range map[string]struct {
		status int
		body   string
		want   uint32
	}{
		"current":  {200, `{"client_revision":3000,"extra":1}`, 3000},
		"old":      {200, `{"client_revision":1999,"extra":1}`, 2000},
		"redirect": {302, `{"client_revision":3000,"extra":1}`, 2000},
		"missing":  {200, "", 2000},
		"bounds":   {200, strings.Repeat("x", 2<<20) + `"client_revision":3000,`, 2000},
		"offline":  {0, "", 2000},
	} {
		t.Run(name, func(t *testing.T) {
			calls := 0
			transport := fakeRevision(func(r *http.Request) (*http.Response, error) {
				calls++
				if r.URL.Host != "web.whatsapp.com" || r.URL.RawQuery != "" || r.Body != nil || r.Header.Get("Authorization") != "" || r.Header.Get("Cookie") != "" {
					t.Fatal("unexpected request")
				}
				if tc.status == 0 {
					return nil, http.ErrNotSupported
				}
				return &http.Response{StatusCode: tc.status, Header: http.Header{"Location": {"https://example.invalid"}}, Body: io.NopCloser(strings.NewReader(tc.body)), Request: r}, nil
			})
			got := currentRevision(t.Context(), transport, store.WAVersionContainer{2, 3000, 2000})
			if got[2] != tc.want || calls != 1 {
				t.Fatal("unexpected revision or request count")
			}
		})
	}
}

func TestRevisionTransportRejectsOtherRequests(t *testing.T) {
	transport := revisionTransport{fakeRevision(func(r *http.Request) (*http.Response, error) {
		t.Fatal("unexpected network request")
		return nil, http.ErrNotSupported
	})}
	for _, url := range []string{"http://web.whatsapp.com", "https://example.invalid", "https://web.whatsapp.com/path", "https://web.whatsapp.com/?q=test", "https://web.whatsapp.com/"} {
		req, err := http.NewRequest(http.MethodGet, url, nil)
		if err != nil {
			t.Fatal(err)
		}
		if url == "https://web.whatsapp.com/" {
			req.Header.Set("Cookie", "test=synthetic")
		}
		if _, err := transport.RoundTrip(req); err == nil {
			t.Fatal("request accepted")
		}
	}
}
