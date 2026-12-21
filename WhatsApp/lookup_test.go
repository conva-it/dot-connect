package main

import (
	"strings"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/types"
)

func sampleID(c *composer, jid types.JID) string {
	return c.hash("msg:" + jid.String() + "\x00sample")
}

func lookup(c *composer, id string) reply {
	return issue(c, map[string]string{"op": "lookup", "id": id})
}

func TestSingleMessageLookup(t *testing.T) {
	for _, source := range []types.JID{testPN, testLID} {
		c, f := draftTest(t)
		id := sampleID(c, source)
		if lookup(c, id).Reason != "disabled" {
			t.Fatal("lookup skipped permission")
		}
		authorize(t, c)
		// Older encrypted messages remain selectable, without falling back
		// to the newest message in their chat.
		if err := c.save(c.db, message{ChatID: source.String(), ChatName: "Ada", Text: "synthetic later"}, "newer", time.Now().Unix()+10, false, ""); err != nil {
			t.Fatal("setup failed")
		}
		result := lookup(c, id)
		if result.Event != "contacts" || result.Contacts == nil || len(*result.Contacts) != 1 {
			t.Fatal("expected precisely one contact")
		}
		selected := (*result.Contacts)[0]
		if !handlePattern.MatchString(selected.Handle) || selected.Name != "Ada" || selected.Phone != "+"+testPN.User {
			t.Fatal("wrong preview recipient")
		}
		original := c.handles[selected.Handle]
		if original.source != source || original.messageID != id || len(c.handles) != 1 {
			t.Fatal("lookup not pinned to source")
		}
		preview := issue(c, map[string]string{"op": "prepare", "handle": selected.Handle, "text": "Synthetic test"})
		if preview.Event != "preview" || preview.Name != selected.Name || preview.Phone != selected.Phone || f.checks != 0 || f.calls != 0 {
			t.Fatal("premature transmission or changed preview")
		}
		if confirm(c, preview.Token).Event != "sent" || f.calls != 1 || f.to != original || f.text != "Synthetic test" {
			t.Fatal("synthetic delivery mismatch")
		}
	}
}

func TestLookupDeniesInvalidSelection(t *testing.T) {
	c, f := draftTest(t)
	authorize(t, c)
	for _, input := range []map[string]string{
		{"op": "lookup", "id": testPN.String()},
		{"op": "lookup", "id": strings.Repeat("a", 32)},
		{"op": "lookup", "id": strings.Repeat("A", 64)},
		{"op": "lookup", "id": sampleID(c, testLID), "phone": "unknown"},
		{"op": "lookup", "id": sampleID(c, testPN), "text": "injected"},
	} {
		if issue(c, input).Reason != "invalid" {
			t.Fatal("malformed lookup accepted")
		}
	}
	for _, id := range []string{strings.Repeat("0", 64), sampleID(c, types.NewJID("123", types.GroupServer)), sampleID(c, types.StatusBroadcastJID), sampleID(c, types.NewJID("123", types.NewsletterServer))} {
		if lookup(c, id).Reason != "unavailable" {
			t.Fatal("invalid source resolved")
		}
	}
	if _, err := c.db.Exec("INSERT INTO blocked VALUES(?,?)", c.hash("chat:"+testPN.String()), "locked"); err != nil {
		t.Fatal("setup failed")
	}
	if lookup(c, sampleID(c, testLID)).Reason != "unavailable" {
		t.Fatal("other address locked")
	}
	c.linkChanged(nil, false)
	if lookup(c, sampleID(c, testPN)).Reason != "offline" || f.checks != 0 || f.calls != 0 {
		t.Fatal("offline access or network call")
	}
}

func TestLookupFailsClosedAfterChange(t *testing.T) {
	for _, test := range []string{"deleted_before_prepare", "deleted_before_confirm", "revoked", "mapping", "corrupt", "expired", "another_lookup"} {
		t.Run(test, func(t *testing.T) {
			c, f := draftTest(t)
			authorize(t, c)
			id := sampleID(c, testPN)
			if err := c.save(c.db, message{ChatID: testPN.String(), ChatName: "Ada", Text: "another"}, "another", time.Now().Unix()+5, false, ""); err != nil {
				t.Fatal("setup failed")
			}
			selected := lookup(c, id)
			if selected.Event != "contacts" {
				t.Fatal("setup lookup failed")
			}
			draft := map[string]string{"op": "prepare", "handle": (*selected.Contacts)[0].Handle, "text": "Synthetic"}
			remove := func() {
				if _, err := c.db.Exec("DELETE FROM messages WHERE id=?", id); err != nil {
					t.Fatal("setup failed")
				}
			}
			if test == "deleted_before_prepare" {
				remove()
				if issue(c, draft).Reason != "unavailable" {
					t.Fatal("stale handle accepted")
				}
				return
			}
			preview := issue(c, draft)
			if preview.Event != "preview" {
				t.Fatal("missing preview")
			}
			switch test {
			case "deleted_before_confirm":
				remove()
			case "revoked":
				c.execute(command{op: "allow_send", enabled: false})
			case "mapping":
				f.dir.lid = types.NewJID("4321", types.HiddenUserServer)
			case "corrupt":
				if _, err := c.db.Exec("UPDATE messages SET payload=zeroblob(48) WHERE id=?", id); err != nil {
					t.Fatal("setup failed")
				}
			case "expired":
				if _, err := c.db.Exec("UPDATE messages SET ts=1 WHERE id=?", id); err != nil {
					t.Fatal("setup failed")
				}
			case "another_lookup":
				lookup(c, sampleID(c, testLID))
			}
			if confirm(c, preview.Token).Event != "send_error" || f.calls != 0 || f.checks != 0 {
				t.Fatal("stale preview accepted")
			}
		})
	}
}
