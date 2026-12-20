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
		DownloadURL: s.cfg.DownloadURL, Phone: s.cfg.SupportPhone,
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
	App, Business, Key, DownloadURL, Phone string
}

var keyEmailHTML = template.Must(template.New("html").Parse(`<!DOCTYPE html>
<html lang="en"><body style="margin:0;padding:24px;background:#f4f5f7;font-family:Arial,Helvetica,sans-serif;font-size:15px;line-height:1.55;color:#1f2933">
<div style="max-width:560px;margin:0 auto;padding:28px;background:#ffffff;border-radius:8px">
<h1 style="margin:0 0 12px;font-size:21px">Your {{.App}} key</h1>
<p style="margin:0 0 16px">This key connects the computers, tablets and phones of <b>{{.Business}}</b> to {{.App}}. Use the same key on each device.</p>
<p style="margin:0 0 8px;text-align:center"><img src="cid:business-key" width="220" height="220" alt="QR code of the key below"></p>
<p style="margin:0 0 20px;padding:12px;background:#f4f5f7;border-radius:6px;text-align:center;font-family:Consolas,Menlo,monospace;font-size:14px;word-break:break-all">{{.Key}}</p>
<p style="margin:0 0 6px"><b>First, install {{.App}}</b></p>
<p style="margin:0 0 16px">{{if .DownloadURL}}Get it from <a href="{{.DownloadURL}}">{{.DownloadURL}}</a>. The page asks for a download code{{if .Phone}}: call us for it{{end}}.{{else}}Install the app on each device.{{end}}</p>
<p style="margin:0 0 6px"><b>On a Windows computer</b></p>
<ol style="margin:0 0 16px;padding-left:22px">
<li>Copy the key above.</li>
<li>In {{.App}}, open Settings, then Network.</li>
<li>Paste it under API Key and click Update.</li>
<li>Close {{.App}} and open it again.</li>
</ol>
<p style="margin:0 0 6px"><b>On an Android tablet or phone</b></p>
<ol style="margin:0 0 16px;padding-left:22px">
<li>In {{.App}}, tap Account, then Server settings.</li>
<li>Tap Scan and point the camera at the code above. The key is saved by itself.</li>
</ol>
<p style="margin:0 0 16px">Reading this email on the same tablet or phone? Copy the key instead, paste it under API Key and tap Save server settings.</p>
<p style="margin:0 0 16px"><b>Keep this email private.</b> Anyone who has the key or the code can connect a device to {{.Business}}. If someone else has seen it, tell us and we will replace the key.</p>
{{if .Phone}}<p style="margin:0">Questions? Call us at {{.Phone}}.</p>{{end}}
</div></body></html>
`))

// Plain text: nothing to escape.
var keyEmailText = texttemplate.Must(texttemplate.New("text").Parse(`This key connects the computers, tablets and phones of {{.Business}} to {{.App}}.
Use the same key on each device:

{{.Key}}

First, install {{.App}}{{if .DownloadURL}} from {{.DownloadURL}}
The page asks for a download code{{if .Phone}}: call us for it{{end}}{{end}}.

On a Windows computer
1. In {{.App}}, open Settings, then Network.
2. Paste the key under API Key and click Update.
3. Close {{.App}} and open it again.

On an Android tablet or phone
1. In {{.App}}, tap Account, then Server settings.
2. Paste the key under API Key and tap Save server settings. If you have the code on
   another screen, tap Scan instead.

Keep this email private. Anyone who has the key can connect a device to {{.Business}}.
If someone else has seen it, tell us and we will replace the key.
{{if .Phone}}
Questions? Call us at {{.Phone}}.
{{end}}`))
