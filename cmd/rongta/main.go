// Command rongta produces and checks small, printer-ready thermal jobs.
package main

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"image"
	_ "image/jpeg"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strings"

	"rongta/escpos"
	"rongta/internal/proof"
	"rongta/internal/settings"
	"rongta/internal/spool"
)

const help = `rongta proof   [-a "Rongta USB" -b "Rongta LAN"] [-out new-folder] [-send]
rongta print   -image receipt.png [-queue "Rongta USB"] [-out new-folder] [-send]
rongta inspect -file receipt.prn [-out new-folder]
rongta settings -file before.bin [-compare after.bin]

Proof makes A and B by default. Provide just -a for one ticket.
Proof and print accept -dots 576|384, -cut none|partial|full and -feed 0..400.
Use -out to save the exact bytes and reconstructed PNGs. Only -send prints.
Use only with known ESC/POS receipt queues. No defaults or auto-detection.
`

func main() {
	if err := run(os.Args[1:], os.Stdout, backend{spool.Port, spool.SendToPort}); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return
		}
		fmt.Fprintln(os.Stderr, "rongta:", err)
		os.Exit(1)
	}
}

type backend struct {
	port func(string) (string, error)
	send func(string, string, []byte) (uint32, error)
}

type ticket struct {
	lane, queue, port string
	job               []byte
}

func run(args []string, w io.Writer, b backend) error {
	if len(args) == 0 || args[0] == "help" || args[0] == "-h" || args[0] == "--help" {
		fmt.Fprint(w, help)
		return nil
	}
	cmd := args[0]
	f := flag.NewFlagSet(cmd, flag.ContinueOnError)
	f.SetOutput(w)
	var file, other, out, a, q2 string
	var send bool
	var o escpos.Options
	switch cmd {
	case "proof", "print":
		f.BoolVar(&send, "send", false, "submit one RAW job per selected queue")
		f.IntVar(&o.Dots, "dots", 576, "printable dots, 576 or 384")
		f.IntVar(&o.Feed, "feed", 80, "extra feed before cut, 0..400 units")
		f.StringVar(&o.Cut, "cut", "none", "none, partial or full (hardware dependent)")
		if cmd == "proof" {
			f.StringVar(&a, "a", "", "first Windows receipt queue")
			f.StringVar(&q2, "b", "", "second Windows receipt queue")
			o.Threshold = 128
		} else {
			f.StringVar(&a, "queue", "", "exact Windows receipt queue")
			f.StringVar(&file, "image", "", "PNG or JPEG at printer resolution, no scaling")
			f.IntVar(&o.Threshold, "threshold", 128, "black below this gray level, 1..255")
		}
	case "inspect", "settings":
		f.StringVar(&file, "file", "", "binary capture to decode offline")
		if cmd == "settings" {
			f.StringVar(&other, "compare", "", "second base-settings capture to compare")
		}
	default:
		return fmt.Errorf("unknown command %q\n%s", cmd, help)
	}
	if cmd != "settings" {
		f.StringVar(&out, "out", "", "new directory for previews")
	}
	if err := f.Parse(args[1:]); err != nil {
		return err
	}
	if f.NArg() != 0 {
		return fmt.Errorf("unexpected argument %q", f.Arg(0))
	}
	if cmd == "settings" {
		return showSettings(w, file, other)
	}
	if cmd == "inspect" {
		data, err := read(file, 2<<20)
		if err != nil {
			return err
		}
		return preview(w, out, []ticket{{lane: "receipt", job: data}}, false)
	}
	if err := o.Validate(); err != nil {
		return err
	}
	if a == "" && (q2 != "" || send) {
		return errors.New("name the first receipt queue explicitly")
	}
	if q2 != "" && strings.EqualFold(a, q2) {
		return errors.New("A and B need distinct Windows queues")
	}
	jobs := []ticket{{lane: "A", queue: a}}
	var runID string
	if cmd == "proof" {
		if q2 != "" || a == "" {
			jobs = append(jobs, ticket{lane: "B", queue: q2})
		}
		var seed [3]byte
		if _, err := rand.Read(seed[:]); err != nil {
			return err
		}
		runID = fmt.Sprintf("%X", seed)
		fmt.Fprintln(w, "Run", runID)
	}
	for i := range jobs {
		t := &jobs[i]
		var img image.Image
		var err error
		if cmd == "proof" {
			img, err = proof.Ticket(t.lane, runID, o.Dots)
		} else {
			img, err = loadImage(file, o.Dots)
		}
		if err != nil {
			return err
		}
		t.job, err = escpos.Encode(img, o)
		if err != nil {
			return err
		}
	}
	if err := preview(w, out, jobs, true); err != nil {
		return err
	}
	if !send {
		fmt.Fprintln(w, "Dry run. No printer opened.")
		return nil
	}
	return dispatch(w, b, jobs)
}

func read(path string, limit int64) ([]byte, error) {
	if path == "" {
		return nil, errors.New("input file required")
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("%q exceeds %d bytes", path, limit)
	}
	return data, nil
}

func loadImage(path string, dots int) (image.Image, error) {
	data, err := read(path, 32<<20)
	if err != nil {
		return nil, err
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	if cfg.Width < 1 || cfg.Height < 1 || cfg.Width > dots || cfg.Height > escpos.MaxRows {
		return nil, fmt.Errorf("size %dx%d exceeds printable bounds, supply a 1:1 image up to %dx%d", cfg.Width, cfg.Height, dots, escpos.MaxRows)
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	return img, err
}

// Decode the actual bytes rather than drawing a separate approximation.
func preview(w io.Writer, dir string, jobs []ticket, saveRaw bool) error {
	for i, t := range jobs {
		r, err := escpos.Decode(t.job)
		if err != nil {
			return err
		}
		s := r.Image.Bounds().Size()
		fmt.Fprintf(w, "%s %q  %dx%d dots  %d bands  feed %d  cut %s  %d bytes  SHA256 %x\n", t.lane, t.queue, s.X, s.Y, r.Bands, r.Feed, r.Cut, len(t.job), sha256.Sum256(t.job))
		if dir == "" {
			continue
		}
		if i == 0 {
			if err := os.Mkdir(dir, 0700); err != nil {
				return fmt.Errorf("use a new output directory: %w", err)
			}
		}
		base := filepath.Join(dir, t.lane)
		var buf bytes.Buffer
		if err := png.Encode(&buf, r.Image); err != nil {
			return err
		}
		if err := os.WriteFile(base+".png", buf.Bytes(), 0600); err != nil {
			return err
		}
		if saveRaw {
			if err := os.WriteFile(base+".prn", t.job, 0600); err != nil {
				return err
			}
		}
	}
	return nil
}

// Complete preflight before submitting anything. Submission itself cannot be
// transactional. Report each result as it arrives even if a peer is blocked.
func dispatch(w io.Writer, b backend, jobs []ticket) error {
	for i := range jobs {
		t := &jobs[i]
		if strings.TrimSpace(t.queue) == "" || t.queue != strings.TrimSpace(t.queue) || strings.ContainsAny(t.queue, "\\/,\x00\r\n") {
			return fmt.Errorf("expected an exact local queue name, got %q", t.queue)
		}
		p, err := b.port(t.queue)
		if err != nil {
			return err
		}
		switch strings.ToUpper(strings.TrimSpace(p)) {
		case "RONGTAUSB PORT:", "FILE:", "PORTPROMPT:", "NUL:", "XPSPORT:", "":
			return fmt.Errorf("%q uses %q, select a separate Windows USB or Standard TCP/IP port", t.queue, p)
		}
		for j := 0; j < i; j++ {
			if strings.EqualFold(jobs[j].port, p) {
				return fmt.Errorf("both queues use %q, nothing submitted", p)
			}
		}
		t.port = p
		fmt.Fprintf(w, "%s %q via %q\n", t.lane, t.queue, p)
	}
	type result struct {
		lane string
		id   uint32
		err  error
	}
	ch := make(chan result, len(jobs))
	for _, t := range jobs {
		go func() {
			id, err := b.send(t.queue, t.port, t.job)
			ch <- result{t.lane, id, err}
		}()
	}
	var failed []error
	for range jobs {
		r := <-ch
		if r.err != nil {
			fmt.Fprintf(w, "%s submission failed: %v\n", r.lane, r.err)
			failed = append(failed, fmt.Errorf("%s: %w", r.lane, r.err))
		} else {
			fmt.Fprintf(w, "%s accepted by Windows as job %d. Check physical output.\n", r.lane, r.id)
		}
	}
	if len(failed) > 0 {
		return fmt.Errorf("check both output and queues before retrying: %w", errors.Join(failed...))
	}
	return nil
}

func showSettings(w io.Writer, file, other string) error {
	parse := func(path string) (map[string]any, error) {
		data, err := read(path, 17)
		if err != nil {
			return nil, err
		}
		return settings.Decode(data)
	}
	a, err := parse(file)
	if err != nil {
		return err
	}
	if other != "" {
		b, err := parse(other)
		if err != nil {
			return err
		}
		for k, v := range a {
			if v == b[k] {
				delete(a, k)
			} else {
				a[k] = map[string]any{"before": v, "after": b[k]}
			}
		}
	}
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	return enc.Encode(a)
}
