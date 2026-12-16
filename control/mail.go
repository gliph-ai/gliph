package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"strings"
	"time"
)

// Outbound mail is one thing: the address-verification code. It goes through
// Pushleft's transactional mail (POST /v1/send with a MAIL_TOKEN), or Amazon
// SES when SES_KEY_ID and SES_SECRET are set (gliph.sh).
type mailer func(to, subject, text string) error

func pushleftMailer(token, from string) mailer {
	if token == "" {
		// Every send fails, so signup says the mail did not go instead of
		// leaving an account that can never be confirmed.
		log.Printf("warning: no MAIL_TOKEN; signups will fail until mail is configured")
		return func(to, subject, text string) error {
			return errors.New("this control plane cannot send mail (no MAIL_TOKEN)")
		}
	}
	client := &http.Client{Timeout: 15 * time.Second}
	return func(to, subject, text string) error {
		body, _ := json.Marshal(map[string]any{"from": from, "to": []string{to}, "subject": subject, "text": text})
		req, err := http.NewRequest("POST", "https://mail.pushleft.dev/v1/send", bytes.NewReader(body))
		if err != nil {
			return err
		}
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		res, err := client.Do(req)
		if err != nil {
			return err
		}
		defer res.Body.Close()
		if res.StatusCode >= 300 {
			detail, _ := io.ReadAll(io.LimitReader(res.Body, 512))
			return fmt.Errorf("mail: HTTP %d: %s", res.StatusCode, strings.TrimSpace(string(detail)))
		}
		return nil
	}
}

// sesMailer sends through Amazon SES (the v2 API), the way the team server
// does: one AWS account sends gliph.sh's mail, so the codes come from the same
// verified domain.
// ponytail: a copy of server/email.go's signer (another Go module); move both
// to a shared package if a third sender appears.
func sesMailer(keyID, secret, region, from string) mailer {
	if region == "" {
		region = "eu-west-1"
	}
	endpoint := "https://email." + region + ".amazonaws.com/v2/email/outbound-emails"
	client := &http.Client{Timeout: 20 * time.Second}
	return func(to, subject, text string) error {
		payload, _ := json.Marshal(map[string]any{
			"FromEmailAddress": from,
			"Destination":      map[string]any{"ToAddresses": []string{to}},
			"Content": map[string]any{"Simple": map[string]any{
				"Subject": map[string]any{"Data": subject, "Charset": "UTF-8"},
				"Body":    map[string]any{"Text": map[string]any{"Data": text, "Charset": "UTF-8"}},
			}},
		})
		req, err := http.NewRequest("POST", endpoint, bytes.NewReader(payload))
		if err != nil {
			return err
		}
		req.Header.Set("Content-Type", "application/json")
		sesSign(req, payload, keyID, secret, region, time.Now().UTC())
		res, err := client.Do(req)
		if err != nil {
			return fmt.Errorf("ses: %w", err)
		}
		defer res.Body.Close()
		if res.StatusCode >= 400 {
			detail, _ := io.ReadAll(io.LimitReader(res.Body, 512))
			return fmt.Errorf("ses: HTTP %d: %s", res.StatusCode, strings.TrimSpace(string(detail)))
		}
		return nil
	}
}

// sesSign applies AWS Signature Version 4 (canonical request, string to sign,
// the four-step key derivation, one header).
func sesSign(req *http.Request, payload []byte, keyID, secret, region string, now time.Time) {
	amzDate, day := now.Format("20060102T150405Z"), now.Format("20060102")
	scope := day + "/" + region + "/ses/aws4_request"
	req.Header.Set("X-Amz-Date", amzDate)
	const signed = "content-type;host;x-amz-date"
	canonical := strings.Join([]string{req.Method, req.URL.Path, "",
		"content-type:" + req.Header.Get("Content-Type") + "\nhost:" + req.URL.Host + "\nx-amz-date:" + amzDate + "\n",
		signed, sha256Hex(payload)}, "\n")
	toSign := strings.Join([]string{"AWS4-HMAC-SHA256", amzDate, scope, sha256Hex([]byte(canonical))}, "\n")
	key := hmacSHA256([]byte("AWS4"+secret), day)
	for _, part := range []string{region, "ses", "aws4_request"} {
		key = hmacSHA256(key, part)
	}
	req.Header.Set("Authorization", fmt.Sprintf("AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s",
		keyID, scope, signed, hex.EncodeToString(hmacSHA256(key, toSign))))
}

func hmacSHA256(key []byte, data string) []byte {
	h := hmac.New(sha256.New, key)
	h.Write([]byte(data))
	return h.Sum(nil)
}

func sha256Hex(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}
