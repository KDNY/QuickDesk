package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// AIProvider is the AI behind the Command Center. Items are what was said and
// done so far, in the provider's own format: whoever keeps them doesn't look
// inside.
type AIProvider interface {
	Name() string // "OpenAI gpt-…"
	Question(text string) json.RawMessage
	Result(call AICall, text string) json.RawMessage
	Reply(ctx context.Context, instructions string, tools []PosAgentTool, items []json.RawMessage) (AIReply, error)
}

// AICall is a tool the AI wants to use.
type AICall struct {
	ID, Tool  string
	Arguments json.RawMessage
}

type AIReply struct {
	Text                      string
	Calls                     []AICall          // none = it is done
	Items                     []json.RawMessage // to be kept, before the results
	InputTokens, OutputTokens int
}

// AIError is a problem in words for the administrator.
type AIError struct{ Text string }

func (e *AIError) Error() string { return e.Text }

const (
	openAIMaxOutput   = 16000 // thinking included
	openAIMaxResponse = 8 * 1024 * 1024
	openAITimeout     = 2 * time.Minute
)

type openAI struct {
	key, model, url string
	client          *http.Client
	wait            time.Duration // before the second try
}

// NewOpenAI returns nil without a key: the Command Center is off.
func NewOpenAI(key, model, baseURL string) (AIProvider, error) {
	key, model = strings.TrimSpace(key), strings.TrimSpace(model)
	if key == "" {
		return nil, nil
	}
	if model == "" || len(model) > 80 {
		return nil, errors.New("OPENAI_MODEL is not valid")
	}
	u, err := url.Parse(strings.TrimRight(strings.TrimSpace(baseURL), "/"))
	if err != nil || u.Host == "" || (u.Scheme != "https" && !(u.Scheme == "http" && (u.Hostname() == "127.0.0.1" || u.Hostname() == "localhost"))) {
		return nil, errors.New("OPENAI_BASE_URL must start with https://")
	}
	return &openAI{key: key, model: model, url: u.String() + "/responses", wait: 2 * time.Second, client: &http.Client{
		Timeout: openAITimeout,
		// The key and what guests ordered go to this one address only.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}, nil
}

func (o *openAI) Name() string { return "OpenAI " + o.model }

func (o *openAI) Question(text string) json.RawMessage {
	b, _ := json.Marshal(map[string]string{"role": "user", "content": text})
	return b
}

func (o *openAI) Result(call AICall, text string) json.RawMessage {
	b, _ := json.Marshal(map[string]string{"type": "function_call_output", "call_id": call.ID, "output": text})
	return b
}

func (o *openAI) Reply(ctx context.Context, instructions string, tools []PosAgentTool, items []json.RawMessage) (AIReply, error) {
	list := make([]map[string]interface{}, 0, len(tools))
	for _, t := range tools {
		// Not strict: that would need every optional parameter to be required.
		// The POS checks them all anyway.
		list = append(list, map[string]interface{}{"type": "function", "name": t.Name, "description": t.Description, "parameters": t.Schema, "strict": false})
	}
	body, err := json.Marshal(map[string]interface{}{
		"model": o.model, "instructions": instructions, "tools": list, "input": items,
		"store": false, "max_output_tokens": openAIMaxOutput,
	})
	if err != nil {
		return AIReply{}, err
	}
	text, again, err := o.send(ctx, body)
	if err != nil && again {
		select {
		case <-ctx.Done():
			return AIReply{}, ctx.Err()
		case <-time.After(o.wait):
		}
		text, _, err = o.send(ctx, body)
	}
	if err != nil {
		return AIReply{}, err
	}
	return readOpenAI(text)
}

// send returns the body of a good answer, or whether it is worth another try.
func (o *openAI) send(ctx context.Context, body []byte) ([]byte, bool, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, o.url, bytes.NewReader(body))
	if err != nil {
		return nil, false, err
	}
	req.Header.Set("Authorization", "Bearer "+o.key)
	req.Header.Set("Content-Type", "application/json")
	res, err := o.client.Do(req)
	if err != nil {
		log.Printf("[openai] no answer: %v", err)
		return nil, true, &AIError{"OpenAI could not be reached. Try again."}
	}
	defer res.Body.Close()
	text, err := io.ReadAll(io.LimitReader(res.Body, openAIMaxResponse+1))
	if err != nil || len(text) > openAIMaxResponse {
		log.Printf("[openai] answer not read (%d bytes): %v", len(text), err)
		return nil, true, &AIError{"The answer of OpenAI could not be read. Try again."}
	}
	if res.StatusCode == http.StatusOK {
		return text, false, nil
	}
	var problem struct {
		Error struct {
			Code  interface{} `json:"code"`
			Type  string      `json:"type"`
			Param interface{} `json:"param"`
		} `json:"error"`
	}
	_ = json.Unmarshal(text, &problem)
	code := fmt.Sprint(problem.Error.Code)
	// Without its message: that can repeat part of the key or the question.
	log.Printf("[openai] HTTP %d, code %.60q, type %.60q, param %.60q", res.StatusCode, code, problem.Error.Type, fmt.Sprint(problem.Error.Param))
	switch {
	case res.StatusCode == 401 || res.StatusCode == 403:
		return nil, false, &AIError{"OpenAI refused the key of this server (OPENAI_API_KEY)."}
	case code == "insufficient_quota" || problem.Error.Type == "insufficient_quota":
		return nil, false, &AIError{"The OpenAI account has no credit left, or reached its limit."}
	case code == "model_not_found":
		return nil, false, &AIError{"OpenAI doesn't know the model of this server (OPENAI_MODEL)."}
	case code == "context_length_exceeded":
		return nil, false, errPosChatLong
	case res.StatusCode == 429:
		return nil, true, &AIError{"OpenAI is too busy for this account now. Try again in a minute."}
	case res.StatusCode >= 500:
		return nil, true, &AIError{"OpenAI has a problem now. Try again."}
	}
	return nil, false, &AIError{fmt.Sprintf("OpenAI refused the request (HTTP %d). The log of the server says more.", res.StatusCode)}
}

func readOpenAI(text []byte) (AIReply, error) {
	unreadable := &AIError{"The answer of OpenAI could not be read. Try again."}
	var r struct {
		Status     string            `json:"status"`
		Output     []json.RawMessage `json:"output"`
		Incomplete struct {
			Reason string `json:"reason"`
		} `json:"incomplete_details"`
		Usage struct {
			Input  int `json:"input_tokens"`
			Output int `json:"output_tokens"`
		} `json:"usage"`
	}
	if json.Unmarshal(text, &r) != nil {
		return AIReply{}, unreadable
	}
	out := AIReply{Items: r.Output, InputTokens: r.Usage.Input, OutputTokens: r.Usage.Output}
	// Half an answer can hold half a command, so nothing of it is used.
	if r.Status == "incomplete" {
		if r.Incomplete.Reason == "content_filter" {
			return out, &AIError{"OpenAI stopped this answer with its content filter."}
		}
		return out, &AIError{"The answer got too long. Ask for less at a time."}
	}
	if r.Status != "completed" {
		log.Printf("[openai] response status %.40q", r.Status)
		return out, &AIError{"OpenAI could not finish the answer. Try again."}
	}
	var said []string
	for _, raw := range r.Output {
		var item struct {
			Type      string `json:"type"`
			CallID    string `json:"call_id"`
			Name      string `json:"name"`
			Arguments string `json:"arguments"`
			Content   []struct {
				Type    string `json:"type"`
				Text    string `json:"text"`
				Refusal string `json:"refusal"`
			} `json:"content"`
		}
		if json.Unmarshal(raw, &item) != nil {
			return out, unreadable
		}
		switch item.Type {
		case "function_call":
			out.Calls = append(out.Calls, AICall{ID: item.CallID, Tool: item.Name, Arguments: json.RawMessage(item.Arguments)})
		case "message":
			for _, c := range item.Content {
				if t := c.Text + c.Refusal; t != "" {
					said = append(said, t)
				}
			}
		}
	}
	out.Text = strings.TrimSpace(strings.Join(said, "\n\n"))
	return out, nil
}
