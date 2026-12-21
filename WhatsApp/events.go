package main

import (
	"cmp"
	"context"
	"strings"
	"sync"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/appstate"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

// This receiver handles inbound events only. Consume text supplied by the
// linked device protocol. Never follow URLs or fetch message attachments.
type receiver struct {
	client *whatsmeow.Client
	*archive
	names sync.Map
}

func allowedChat(jid types.JID) bool {
	return jid.User != "" && (jid.Server == types.DefaultUserServer || jid.Server == types.HiddenUserServer || jid.Server == types.GroupServer)
}

func (r *receiver) accept(ctx context.Context, event any) error {
	switch e := event.(type) {
	case *events.Message:
		return r.record(ctx, r.db, e, false)
	case *events.HistorySync:
		return r.history(ctx, e)
	case *events.DeleteForMe:
		if e.MessageID != "" {
			return r.removeChat(ctx, r.db, e.ChatJID.ToNonAD(), e.MessageID, e.Timestamp.Unix())
		}
	case *events.ClearChat:
		return r.removeChat(ctx, r.db, e.JID.ToNonAD(), "", e.Timestamp.Unix())
	case *events.DeleteChat:
		return r.removeChat(ctx, r.db, e.JID.ToNonAD(), "", e.Timestamp.Unix())
	case *events.GroupInfo:
		jid := e.JID.ToNonAD()
		if e.Name != nil && e.Name.Name != "" {
			r.names.Store(jid, e.Name.Name)
		}
		if e.Ephemeral != nil {
			return r.restrict(ctx, jid, "temporary", e.Ephemeral.IsEphemeral)
		}
	case *events.AppState:
		if action := e.GetLockChatAction(); action != nil && len(e.Index) > 1 && e.Index[0] == appstate.IndexLock {
			if jid, err := types.ParseJID(e.Index[1]); err == nil && allowedChat(jid) {
				return r.restrict(ctx, jid.ToNonAD(), "locked", action.GetLocked())
			}
		}
	}
	return nil
}

// A private chat can use a phone JID or a linked identifier. Apply a
// restriction to both when the local device has a bidirectional mapping.
// No directory lookup is sent to WhatsApp.
func (r *receiver) alternate(ctx context.Context, jid types.JID) (types.JID, error) {
	store := r.client.Store
	if store == nil || store.LIDs == nil || jid.Server == types.GroupServer {
		return types.EmptyJID, nil
	}
	alt, err := store.GetAltJID(ctx, jid)
	if err != nil || alt.IsEmpty() {
		return types.EmptyJID, err
	}
	back, err := store.GetAltJID(ctx, alt)
	if err != nil || back != jid {
		return types.EmptyJID, invalid
	}
	return alt, nil
}

// A delete or revocation may name the same chat differently from history.
func (r *receiver) removeChat(ctx context.Context, db sqlWriter, jid types.JID, messageID string, ts int64) error {
	if !allowedChat(jid) {
		return nil
	}
	alt, err := r.alternate(ctx, jid)
	if err != nil {
		return err
	}
	if err = r.remove(db, jid.String(), messageID, ts); err != nil || alt.IsEmpty() {
		return err
	}
	return r.remove(db, alt.String(), messageID, ts)
}

// Remove old rows and prevent delayed history from reintroducing them.
func (r *receiver) restrict(ctx context.Context, jid types.JID, reason string, blocked bool) error {
	alt, err := r.alternate(ctx, jid)
	if err != nil {
		return err
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, id := range []types.JID{jid, alt} {
		if id.IsEmpty() {
			continue
		}
		chat := r.hash("chat:" + id.String())
		if !blocked {
			if _, err = tx.Exec("DELETE FROM blocked WHERE chat=? AND reason=?", chat, reason); err != nil {
				return err
			}
			continue
		}
		r.names.Delete(id)
		if _, err = tx.Exec("INSERT OR IGNORE INTO blocked(chat,reason) VALUES (?,?)", chat, reason); err != nil {
			return err
		}
		if _, err = tx.Exec("DELETE FROM messages WHERE chat=?", chat); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func (r *receiver) history(ctx context.Context, e *events.HistorySync) error {
	for _, conv := range e.Data.GetConversations() {
		jid, err := types.ParseJID(conv.GetID())
		if err != nil || !allowedChat(jid) {
			continue
		}
		jid = jid.ToNonAD()
		if conv.GetLocked() {
			if err = r.restrict(ctx, jid, "locked", true); err != nil {
				return err
			}
		}
		if conv.GetEphemeralExpiration() > 0 {
			if err = r.restrict(ctx, jid, "temporary", true); err != nil {
				return err
			}
		}
		if conv.GetLocked() || conv.GetEphemeralExpiration() > 0 {
			continue
		}
		if name := cmp.Or(conv.GetDisplayName(), conv.GetName()); name != "" {
			r.names.Store(jid, name)
		}
		// Bound transaction duration so the Python reader can keep paging.
		entries := conv.GetMessages()
		for len(entries) > 0 {
			count := min(200, len(entries))
			tx, err := r.db.BeginTx(ctx, nil)
			if err != nil {
				return err
			}
			for _, wrapped := range entries[:count] {
				if ctx.Err() != nil {
					tx.Rollback()
					return ctx.Err()
				}
				raw := wrapped.GetMessage()
				if raw.GetMessage() == nil || raw.GetKey().GetID() == "" {
					continue
				}
				msg, parseErr := r.client.ParseWebMessage(jid, raw)
				if parseErr != nil || msg == nil {
					continue
				}
				if err = r.record(ctx, tx, msg, true); err != nil {
					tx.Rollback()
					return err
				}
			}
			if err = tx.Commit(); err != nil {
				return err
			}
			entries = entries[count:]
		}
	}
	return nil
}

func (r *receiver) record(ctx context.Context, db sqlWriter, e *events.Message, history bool) error {
	jid := e.Info.Chat.ToNonAD()
	if !allowedChat(jid) {
		return nil
	}
	chat := jid.String()
	id := e.Info.ID
	ts := e.Info.Timestamp.Unix()
	data := e.Message
	if p := data.GetProtocolMessage(); p != nil {
		switch p.GetType() {
		case waE2E.ProtocolMessage_REVOKE:
			if target := p.GetKey().GetID(); target != "" {
				return r.removeChat(ctx, db, jid, target, ts)
			}
		case waE2E.ProtocolMessage_MESSAGE_EDIT:
			id = p.GetKey().GetID()
			data = p.GetEditedMessage()
		case waE2E.ProtocolMessage_EPHEMERAL_SETTING:
			if !history {
				return r.restrict(ctx, jid, "temporary", p.GetEphemeralExpiration() > 0)
			}
		}
	}
	web := e.SourceWebMsg
	if e.IsEphemeral || e.IsViewOnce || e.IsViewOnceV2 || e.IsViewOnceV2Extension ||
		web.GetEphemeralDuration() != 0 || web.GetEphemeralStartTimestamp() != 0 || web.GetEphemeralExpirationTimestamp() != 0 ||
		data.GetExtendedTextMessage().GetContextInfo().GetExpiration() > 0 {
		return nil
	}
	body := cmp.Or(data.GetConversation(), data.GetExtendedTextMessage().GetText())
	if strings.TrimSpace(body) == "" || len(body) > 256*1024 || id == "" {
		return nil
	}
	group := jid.Server == types.GroupServer
	name, _ := r.names.Load(jid)
	chatName, _ := name.(string)
	if chatName == "" && !group && r.client.Store != nil && r.client.Store.Contacts != nil {
		if info, err := r.client.Store.Contacts.GetContact(ctx, jid); err == nil {
			chatName = cmp.Or(info.FullName, info.FirstName, info.PushName, info.BusinessName)
			if chatName != "" {
				r.names.Store(jid, chatName)
			}
		}
	}
	if chatName == "" && group && !history {
		chatName = r.previousName(chat)
		if chatName != "" {
			r.names.Store(jid, chatName)
		}
	}
	author := cmp.Or(e.Info.PushName, e.Info.Sender.ToNonAD().String())
	if e.Info.IsFromMe {
		author = "Me"
	} else if !group {
		chatName = cmp.Or(chatName, author)
	}
	// A mapping may have become available only after the lock event.
	alt, err := r.alternate(ctx, jid)
	if err != nil {
		return err
	}
	return r.save(db, message{ChatID: chat, ChatName: cmp.Or(chatName, chat), Author: author, Text: body, FromMe: e.Info.IsFromMe, IsGroup: group}, id, ts, history, alt.String())
}
