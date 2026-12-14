// Command songbindle-core is the engine behind the native macOS app. It runs
// as a child process of Songbindle.app and offers every method of ui.App (the
// same ones the Wails window binds) over newline-delimited JSON on stdin and
// stdout:
//
//	app -> core  {"id":1,"method":"Storages","params":[]}
//	core -> app  {"id":1,"result":[...]}            or {"id":1,"error":"..."}
//	core -> app  {"event":"sync:progress","data":[...]}
//	core -> app  {"req":7,"kind":"pickDir","title":"..."}   (a folder dialog)
//	app -> core  {"reply":7,"result":"/Users/me/Music"}     ("" when cancelled)
//
// The first line it writes is the "ready" event, which carries the address of
// the local preview-audio server (ui.App.Media). Closing stdin ends the process.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/zanidnik-lgtm/songbindle/app/ui"
)

type request struct {
	ID     int64             `json:"id"`
	Method string            `json:"method"`
	Params []json.RawMessage `json:"params"`
	Reply  *int64            `json:"reply"`
	Result json.RawMessage   `json:"result"`
}

type bridge struct {
	app     *ui.App
	methods map[string]reflect.Value
	outMu   sync.Mutex
	out     *bufio.Writer

	reqID   atomic.Int64
	waitMu  sync.Mutex
	waiting map[int64]chan json.RawMessage
}

// hidden are methods of ui.App that the app must not call over the bridge.
var hidden = map[string]bool{"Startup": true, "Media": true}

var errType = reflect.TypeOf((*error)(nil)).Elem()

func newBridge(a *ui.App) *bridge {
	b := &bridge{app: a, methods: map[string]reflect.Value{}, out: bufio.NewWriter(os.Stdout), waiting: map[int64]chan json.RawMessage{}}
	v := reflect.ValueOf(a)
	t := v.Type()
	for i := 0; i < t.NumMethod(); i++ {
		m := t.Method(i)
		if !hidden[m.Name] {
			b.methods[m.Name] = v.Method(i)
		}
	}
	return b
}

func (b *bridge) write(v any) {
	data, err := json.Marshal(v)
	if err != nil {
		data, _ = json.Marshal(map[string]any{"event": "core:error", "data": []any{err.Error()}})
	}
	b.outMu.Lock()
	defer b.outMu.Unlock()
	b.out.Write(data)
	b.out.WriteByte('\n')
	b.out.Flush()
}

func (b *bridge) emit(event string, data ...any) {
	if data == nil {
		data = []any{}
	}
	b.write(map[string]any{"event": event, "data": data})
}

// ask sends a request to the app and waits for its reply.
func (b *bridge) ask(kind, title string) (json.RawMessage, error) {
	id := b.reqID.Add(1)
	ch := make(chan json.RawMessage, 1)
	b.waitMu.Lock()
	b.waiting[id] = ch
	b.waitMu.Unlock()
	b.write(map[string]any{"req": id, "kind": kind, "title": title})
	r, ok := <-ch
	if !ok {
		return nil, errors.New("the app closed")
	}
	return r, nil
}

func (b *bridge) pickDir(title string) func() (string, error) {
	return func() (string, error) {
		r, err := b.ask("pickDir", title)
		if err != nil {
			return "", err
		}
		var dir string
		if err := json.Unmarshal(r, &dir); err != nil {
			return "", err
		}
		return dir, nil
	}
}

func (b *bridge) call(req request) {
	resp := map[string]any{"id": req.ID}
	defer func() {
		if r := recover(); r != nil {
			resp["error"] = fmt.Sprintf("internal error in %s: %v", req.Method, r)
			delete(resp, "result")
			b.write(resp)
		}
	}()
	m, ok := b.methods[req.Method]
	if !ok {
		resp["error"] = "unknown method " + req.Method
		b.write(resp)
		return
	}
	mt := m.Type()
	if len(req.Params) != mt.NumIn() {
		resp["error"] = fmt.Sprintf("%s takes %d arguments, got %d", req.Method, mt.NumIn(), len(req.Params))
		b.write(resp)
		return
	}
	args := make([]reflect.Value, mt.NumIn())
	for i := range args {
		p := reflect.New(mt.In(i))
		if err := json.Unmarshal(req.Params[i], p.Interface()); err != nil {
			resp["error"] = fmt.Sprintf("%s argument %d: %v", req.Method, i+1, err)
			b.write(resp)
			return
		}
		args[i] = p.Elem()
	}
	outs := m.Call(args)
	var result any
	for _, o := range outs {
		if o.Type() == errType {
			if !o.IsNil() {
				resp["error"] = o.Interface().(error).Error()
			}
			continue
		}
		result = o.Interface()
	}
	if _, failed := resp["error"]; !failed {
		resp["result"] = result
	}
	b.write(resp)
}

func main() {
	log.SetOutput(os.Stderr)
	log.SetPrefix("songbindle-core: ")
	a := ui.New()
	b := newBridge(a)
	a.Emit = b.emit
	a.PickDir = b.pickDir("Choose the player's drive or a folder with music")
	a.PickLibraryDir = b.pickDir("Choose a folder with your music on this computer")
	a.PickBackupDir = b.pickDir("Choose a folder on this computer for the backup")
	a.OpenURL = func(u string) {
		if strings.HasPrefix(u, "https://") || strings.HasPrefix(u, "http://") {
			b.emit("core:openURL", u)
		}
	}
	a.Startup(context.Background())

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	go http.Serve(ln, a.Media())
	b.emit("ready", map[string]any{"mediaBase": "http://" + ln.Addr().String(), "version": ui.Version})

	var inflight sync.WaitGroup
	sc := bufio.NewScanner(os.Stdin)
	sc.Buffer(make([]byte, 1<<20), 64<<20)
	for sc.Scan() {
		var req request
		if err := json.Unmarshal(sc.Bytes(), &req); err != nil {
			b.emit("core:error", "unreadable request: "+err.Error())
			continue
		}
		if req.Reply != nil {
			b.waitMu.Lock()
			ch := b.waiting[*req.Reply]
			delete(b.waiting, *req.Reply)
			b.waitMu.Unlock()
			if ch != nil {
				ch <- req.Result
			}
			continue
		}
		if req.Params == nil {
			req.Params = []json.RawMessage{}
		}
		inflight.Add(1)
		go func() { defer inflight.Done(); b.call(req) }()
	}
	// stdin closed: the app is gone. Release calls waiting for a dialog, and let
	// the calls in flight answer (no one may read them, but a write in progress ends cleanly).
	b.waitMu.Lock()
	for id, ch := range b.waiting {
		close(ch)
		delete(b.waiting, id)
	}
	b.waitMu.Unlock()
	inflight.Wait()
}
