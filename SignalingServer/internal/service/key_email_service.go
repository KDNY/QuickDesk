package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html/template"
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"io"
	"net/http"
	"net/mail"
	"strings"
	texttemplate "text/template"
	"time"

	"quickdesk/signaling/internal/config"

	"github.com/boombuler/barcode/qr"
)

var (
	ErrEmailOff     = errors.New("email is not set up on this server (RESEND_API_KEY and EMAIL_FROM)")
	ErrEmailAddress = errors.New("enter one email address, like name@example.com")
	ErrEmailFailed  = errors.New("the email was not sent")
)

// A variable so tests can point it at a local server.
var resendURL = "https://api.resend.com/emails"

// KeyEmailService emails a business its new app key through Resend, as a QR
// code and as text.
type KeyEmailService struct {
	cfg      config.EmailConfig
	settings *SettingsService
	client   *http.Client
}

func NewKeyEmailService(cfg config.EmailConfig, settings *SettingsService) *KeyEmailService {
	return &KeyEmailService{cfg: cfg, settings: settings, client: &http.Client{Timeout: 20 * time.Second}}
}

// Enabled reports whether this server can send email.
func (s *KeyEmailService) Enabled() bool { return s.cfg.Enabled }

// ParseEmail returns the bare address. Names, lists and line breaks are refused.
func ParseEmail(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	a, err := mail.ParseAddress(raw)
	if err != nil || a.Address != raw || len(raw) > 254 {
		return "", ErrEmailAddress
	}
	return raw, nil
}

// Send emails the key of a business. Errors never contain the key.
func (s *KeyEmailService) Send(ctx context.Context, to, business, key string) error {
	if !s.Enabled() {
		return ErrEmailOff
	}
	code, err := qrPNG(key)
	if err != nil {
		return err
	}
	data := keyEmailData{
		App: s.settings.Get().SiteName, Business: business, Key: key,
		DownloadURL: s.cfg.DownloadURL, DownloadCode: s.cfg.DownloadCode, Phone: s.cfg.SupportPhone,
	}
	var html, text bytes.Buffer
	if err := keyEmailHTML.Execute(&html, data); err != nil {
		return err
	}
	if err := keyEmailText.Execute(&text, data); err != nil {
		return err
	}
	body, err := json.Marshal(map[string]interface{}{
		"from":    s.cfg.From,
		"to":      []string{to},
		"subject": fmt.Sprintf("Your %s key for %s", data.App, business),
		"html":    html.String(),
		"text":    text.String(),
		// Mail apps block data: images, so the code travels as an inline file.
		"attachments": []map[string]interface{}{{
			"filename": "business-key.png", "content_type": "image/png", "content_id": "business-key", "content": code,
		}},
	})
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, resendURL, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+s.cfg.ResendKey)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "quickdesk-signaling")
	resp, err := s.client.Do(req)
	if err != nil {
		return fmt.Errorf("%w, or Resend did not confirm it: %v", ErrEmailFailed, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 == 2 {
		return nil
	}
	var problem struct {
		Message string `json:"message"`
	}
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	_ = json.Unmarshal(raw, &problem)
	return fmt.Errorf("%w. Resend says (%d): %s", ErrEmailFailed, resp.StatusCode, problem.Message)
}

// qrPNG draws text as a QR code with the white border scanners need.
func qrPNG(text string) ([]byte, error) {
	const module, border = 8, 4
	code, err := qr.Encode(text, qr.M, qr.Auto)
	if err != nil {
		return nil, err
	}
	n := code.Bounds().Dx()
	img := image.NewPaletted(image.Rect(0, 0, (n+2*border)*module, (n+2*border)*module), color.Palette{color.White, color.Black})
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			if r, _, _, _ := code.At(x, y).RGBA(); r == 0 {
				at := image.Pt((x+border)*module, (y+border)*module)
				draw.Draw(img, image.Rectangle{Min: at, Max: at.Add(image.Pt(module, module))}, image.Black, image.Point{}, draw.Src)
			}
		}
	}
	var out bytes.Buffer
	err = png.Encode(&out, img)
	return out.Bytes(), err
}

type keyEmailData struct {
	App, Business, Key, DownloadURL, DownloadCode, Phone string
}

// DownloadName is the download address the way people type it.
func (d keyEmailData) DownloadName() string {
	return strings.TrimSuffix(strings.TrimPrefix(d.DownloadURL, "https://"), "/")
}

var keyEmailHTML = template.Must(template.New("html").Parse(`<!DOCTYPE html>
<html lang="en"><body style="margin:0;padding:24px;background:#f4f5f7;font-family:Arial,Helvetica,sans-serif;font-size:15px;line-height:1.55;color:#1f2933">
<div style="max-width:560px;margin:0 auto;padding:28px;background:#ffffff;border-radius:8px">
<h1 style="margin:0 0 12px;font-size:21px">Set up {{.App}}</h1>
<p style="margin:0 0 20px">Three steps connect a computer, tablet or phone of <b>{{.Business}}</b> to {{.App}}. Do them on each device.</p>
<p style="margin:0 0 6px;font-size:17px"><b>1. Download the app</b></p>
<p style="margin:0 0 20px">{{if .DownloadURL}}On the device, go to <a href="{{.DownloadURL}}">{{.DownloadName}}</a> and choose <b>{{.App}}</b>, then Windows or Android. {{if .DownloadCode}}The page asks for a download code: <b>{{.DownloadCode}}</b>{{else}}The page asks for a download code{{if .Phone}}: call us at {{.Phone}} for it{{end}}.{{end}}{{else}}Get {{.App}} on the device.{{end}}</p>
<p style="margin:0 0 6px;font-size:17px"><b>2. Install it</b></p>
<ul style="margin:0 0 20px;padding-left:22px">
<li><b>Android:</b> open the downloaded file and tap Install. If Android asks, tap Settings, allow your browser to install apps, then go back and tap Install again.</li>
<li><b>Windows:</b> open the downloaded file and follow the steps. If it says "Windows protected your PC", click More info, then Run anyway.</li>
</ul>
<p style="margin:0 0 6px;font-size:17px"><b>3. Scan this code, or paste the key</b></p>
<p style="margin:0 0 8px;text-align:center"><img src="cid:business-key" width="220" height="220" alt="QR code of the key below"></p>
<p style="margin:0 0 4px;text-align:center">The same key as text:</p>
<p style="margin:0 0 16px;padding:12px;background:#f4f5f7;border-radius:6px;text-align:center;font-family:Consolas,Menlo,monospace;font-size:14px;word-break:break-all">{{.Key}}</p>
<ul style="margin:0 0 20px;padding-left:22px">
<li><b>Android:</b> open this email on another screen. In {{.App}}, tap Account, then Server settings, then Scan, and point the camera at the code. The key is saved by itself. No other screen? Copy the key, paste it under API Key and tap Save server settings.</li>
<li><b>Windows:</b> copy the key. In {{.App}}, open Settings, then Network. Paste it under API Key and click Update. Close {{.App}} and open it again.</li>
</ul>
<p style="margin:0 0 16px"><b>Keep this email private.</b> Anyone who has the key or the code can connect a device to {{.Business}}. If someone else has seen it, tell us and we will replace the key.</p>
{{if .Phone}}<p style="margin:0">Questions? Call us at {{.Phone}}.</p>{{end}}
</div></body></html>
`))

// Plain text: nothing to escape.
var keyEmailText = texttemplate.Must(texttemplate.New("text").Parse(`Three steps connect a computer, tablet or phone of {{.Business}} to {{.App}}.
Do them on each device.

1. Download the app
{{if .DownloadURL}}On the device, go to {{.DownloadURL}}
and choose {{.App}}, then Windows or Android.
{{if .DownloadCode}}The page asks for a download code: {{.DownloadCode}}{{else}}The page asks for a download code{{if .Phone}}: call us at {{.Phone}} for it{{end}}.{{end}}{{else}}Get {{.App}} on the device.{{end}}

2. Install it
- Android: open the downloaded file and tap Install. If Android asks, tap Settings,
  allow your browser to install apps, then go back and tap Install again.
- Windows: open the downloaded file and follow the steps. If it says
  "Windows protected your PC", click More info, then Run anyway.

3. Add your key
{{.Key}}

- Android: in {{.App}}, tap Account, then Server settings. Paste the key under API Key
  and tap Save server settings. If you can see the QR code on another screen, tap Scan instead.
- Windows: in {{.App}}, open Settings, then Network. Paste the key under API Key and
  click Update. Close {{.App}} and open it again.

Keep this email private. Anyone who has the key can connect a device to {{.Business}}.
If someone else has seen it, tell us and we will replace the key.
{{if .Phone}}
Questions? Call us at {{.Phone}}.
{{end}}`))
