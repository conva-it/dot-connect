package main

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"syscall"
	"time"

	"github.com/ncruces/go-sqlite3"
	"github.com/ncruces/go-sqlite3/driver"
	_ "github.com/ncruces/go-sqlite3/vfs/adiantum"
	"go.mau.fi/whatsmeow/store/sqlstore"
)

const retention = 90 * 24 * time.Hour

var invalid = errors.New("invalid storage")
var busy = errors.New("worker active")

type workspace struct {
	dir  string
	lock *os.File
}

func workspaceRoot(home string) string {
	return filepath.Join(home, "Library", "Application Support", "DotConnectOSS")
}

func openWorkspace(root string) (*workspace, error) {
	dir := filepath.Join(root, "WhatsApp")
	for _, path := range []string{root, dir} {
		if err := os.Mkdir(path, 0700); err != nil && !os.IsExist(err) {
			return nil, invalid
		}
		st, err := os.Lstat(path)
		if err != nil || !st.IsDir() || st.Mode().Perm() != 0700 || int(st.Sys().(*syscall.Stat_t).Uid) != os.Getuid() {
			return nil, invalid
		}
	}
	ws := &workspace{dir: dir}
	for _, name := range append(files("session.db", "messages.db"), "worker.lock") {
		st, err := os.Lstat(filepath.Join(dir, name))
		if os.IsNotExist(err) {
			continue
		}
		if err != nil || !st.Mode().IsRegular() || st.Mode().Perm()&0077 != 0 || st.Sys().(*syscall.Stat_t).Nlink != 1 || int(st.Sys().(*syscall.Stat_t).Uid) != os.Getuid() {
			return nil, invalid
		}
	}
	f, err := os.OpenFile(filepath.Join(dir, "worker.lock"), os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return nil, invalid
	}
	if syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		f.Close()
		return nil, busy
	}
	ws.lock = f
	return ws, nil
}

func files(databases ...string) []string {
	var names []string
	for _, file := range databases {
		for _, suffix := range []string{"", "-journal", "-wal", "-shm"} {
			names = append(names, file+suffix)
		}
	}
	return names
}

func (w *workspace) erase() error {
	return w.eraseFiles("session.db", "messages.db")
}
func (w *workspace) eraseFiles(databases ...string) error {
	for _, name := range files(databases...) {
		if err := os.Remove(filepath.Join(w.dir, name)); err != nil && !os.IsNotExist(err) {
			return invalid
		}
	}
	return nil
}

func (w *workspace) dbURI(name string) string {
	return (&url.URL{Scheme: "file", Path: filepath.Join(w.dir, name)}).String()
}

func subkey(key []byte, label string) []byte {
	result, err := hkdf.Key(sha256.New, key, nil, "DotConnectOSS/WhatsApp/v1/"+label, 32)
	if err != nil {
		panic(err)
	}
	return result
}

// Session secrets and whatsmeow's contact data use an encrypted SQLite VFS.
// Key material is supplied at connection initialization; never via argv, URI or logs.
func (w *workspace) session(ctx context.Context, key []byte) (*sqlstore.Container, error) {
	k := subkey(key, "session")
	db, err := driver.Open(w.dbURI("session.db")+"?vfs=adiantum", func(conn *sqlite3.Conn) error {
		return conn.Exec("PRAGMA hexkey='" + hex.EncodeToString(k) + "'; PRAGMA busy_timeout=3000; PRAGMA temp_store=MEMORY; PRAGMA foreign_keys=ON; PRAGMA journal_mode=DELETE;")
	})
	if err != nil {
		return nil, invalid
	}
	db.SetMaxOpenConns(4)
	container := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err = container.Upgrade(ctx); err != nil {
		db.Close()
		return nil, invalid
	}
	return container, nil
}

type archive struct {
	db    *sql.DB
	aead  cipher.AEAD
	index []byte
}

type message struct {
	ChatID   string `json:"chat_id"`
	ChatName string `json:"chat_name"`
	Author   string `json:"author"`
	Text     string `json:"text"`
	FromMe   bool   `json:"from_me"`
	IsGroup  bool   `json:"is_group"`
}

func (w *workspace) messages(key []byte) (*archive, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, invalid
	}
	aead, err := cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return nil, invalid
	}
	db, err := driver.Open(w.dbURI("messages.db") + "?_pragma=busy_timeout(3000)&_pragma=temp_store(memory)")
	if err != nil {
		return nil, invalid
	}
	db.SetMaxOpenConns(1)
	a := &archive{db: db, aead: aead, index: subkey(key, "index")}
	_, err = db.Exec(`
 PRAGMA journal_mode=DELETE;
 PRAGMA secure_delete=ON;
 CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY, ts INTEGER NOT NULL, payload BLOB NOT NULL, chat TEXT NOT NULL);
 CREATE INDEX IF NOT EXISTS recent ON messages(ts DESC,id DESC);
 CREATE INDEX IF NOT EXISTS by_chat ON messages(chat,ts DESC);
 CREATE TABLE IF NOT EXISTS blocked (chat TEXT NOT NULL, reason TEXT NOT NULL, PRIMARY KEY(chat,reason));
 CREATE TABLE IF NOT EXISTS removed (id TEXT PRIMARY KEY, ts INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS attempts (digest TEXT PRIMARY KEY, until_ts INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS owner (singleton INTEGER PRIMARY KEY CHECK(singleton=1), account TEXT NOT NULL);
 `)
	if err != nil || a.prune() != nil {
		db.Close()
		return nil, invalid
	}
	return a, nil
}

func (a *archive) hash(value string) string {
	h := hmac.New(sha256.New, a.index)
	h.Write([]byte(value))
	return hex.EncodeToString(h.Sum(nil))
}

func (a *archive) bind(account string) error {
	if account == "" {
		return invalid
	}
	id := a.hash("owner:" + account)
	if _, err := a.db.Exec("INSERT OR IGNORE INTO owner VALUES(1,?)", id); err != nil {
		return invalid
	}
	var existing string
	if a.db.QueryRow("SELECT account FROM owner WHERE singleton=1").Scan(&existing) != nil || existing != id {
		return invalid
	}
	return nil
}

func (a *archive) prune() error {
	if _, err := a.db.Exec("DELETE FROM attempts WHERE until_ts<=?", time.Now().Unix()); err != nil {
		return invalid
	}
	cutoff := time.Now().Add(-retention).Unix()
	for _, stmt := range []string{"DELETE FROM messages WHERE ts<?", "DELETE FROM removed WHERE ts<?"} {
		if _, err := a.db.Exec(stmt, cutoff); err != nil {
			return invalid
		}
	}
	return nil
}

func aad(id string, ts int64) []byte {
	return []byte("dot-wa-v1:" + id + ":" + strconv.FormatInt(ts, 10))
}

// Group names are not present on every live event. Reuse an authenticated
// name from the latest retained message across process restarts, without a
// separate persistent address book or network lookups.
func (a *archive) previousName(chat string) string {
	var id string
	var ts int64
	var data []byte
	row := a.db.QueryRow("SELECT id,ts,payload FROM messages WHERE chat=? AND length(payload)<=1048576 ORDER BY ts DESC LIMIT 1", a.hash("chat:"+chat))
	if row.Scan(&id, &ts, &data) != nil {
		return ""
	}
	plain, err := a.aead.Open(nil, nil, data, aad(id, ts))
	if err != nil {
		return ""
	}
	defer clear(plain)
	var m message
	if json.Unmarshal(plain, &m) != nil || m.ChatID != chat || m.ChatName == chat {
		return ""
	}
	return m.ChatName
}

type sqlWriter interface {
	Exec(string, ...any) (sql.Result, error)
}

func (a *archive) save(db sqlWriter, m message, rawID string, ts int64, history bool, alternate string) error {
	now := time.Now()
	if m.Text == "" || m.ChatID == "" || rawID == "" || ts < now.Add(-retention).Unix() || ts > now.Add(time.Hour).Unix() {
		return nil
	}
	id := a.hash("msg:" + m.ChatID + "\x00" + rawID)
	chat := a.hash("chat:" + m.ChatID)
	plain, err := json.Marshal(m)
	if err != nil {
		return invalid
	}
	defer clear(plain)
	payload := a.aead.Seal(nil, nil, plain, aad(id, ts))
	statement := "INSERT INTO messages(id,ts,payload,chat) SELECT ?,?,?,? WHERE NOT EXISTS (SELECT 1 FROM blocked WHERE chat IN (?,?)) AND NOT EXISTS (SELECT 1 FROM removed WHERE id=? OR (id=? AND ts>=?)) ON CONFLICT(id) DO "
	if history {
		statement += "NOTHING"
	} else {
		statement += "UPDATE SET payload=excluded.payload, ts=excluded.ts"
	}
	_, err = db.Exec(statement, id, ts, payload, chat, chat, a.hash("chat:"+alternate), id, chat, ts)
	return err
}

func (a *archive) remove(db sqlWriter, chatID, rawID string, ts int64) error {
	if chatID == "" || ts <= 0 {
		return nil
	}
	id := a.hash("chat:" + chatID)

	if rawID != "" {
		id = a.hash("msg:" + chatID + "\x00" + rawID)

	}
	if _, err := db.Exec("INSERT INTO removed(id,ts) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET ts=MAX(ts,excluded.ts)", id, ts); err != nil {
		return err
	}
	var err error
	if rawID != "" {
		_, err = db.Exec("DELETE FROM messages WHERE id=?", id)
	} else {
		_, err = db.Exec("DELETE FROM messages WHERE chat=? AND ts<=?", id, ts)
	}
	return err
}
