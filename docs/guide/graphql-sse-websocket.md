# GraphQL, SSE & WebSocket

Beyond REST/OpenAPI, Specly ships native SwiftNIO support for GraphQL, Server-Sent Events (SSE), and bidirectional WebSockets. You can test all three offline immediately via **Help › Open Sample Playground (REST, GraphQL, SSE, WS)**.

---

## 1. First-Class GraphQL

Select **Body › GraphQL** on any request to open the dedicated GraphQL editor:

- **Query + Variables split editor** with live JSON validation and 1-click **Format**.
- **Multi-operation selector:** when your query document defines multiple named operations, pick which `operationName` to execute without commenting out the others.
- **Live Schema Explorer (`__schema`):** click **Refresh Schema** to introspect your endpoint, browse **Queries**, **Mutations**, **Subscriptions**, and **Types**, filter by name, and click **Insert** to generate starter queries directly into the editor.
- **Canonical YAML storage:** GraphQL bodies persist cleanly in Git as `type: graphql` (with `query`, `variables`, and optional `operationName`), and Postman `mode: "graphql"` requests import natively.

![Specly GraphQL Query, Variables, live Schema Explorer, and validated response](images/graphql-schema.png)

### Example GraphQL Request in YAML

```yaml
method: POST
url: "{{baseUrl}}/graphql"
body:
  type: graphql
  operationName: ListItems
  query: |
    query ListItems($limit: Int) {
      items(limit: $limit) {
        id
        name
        price
        inStock
      }
    }
  variables: |
    {
      "limit": 3
    }
```

---

## 2. Server-Sent Events (SSE) & AI Token Streaming

When an endpoint responds with `Content-Type: text/event-stream` (over `GET` or `POST`, HTTP or HTTPS), Specly automatically switches the response pane into the live **SSE Stream Viewer** powered by incremental SwiftNIO frames (zero full-body buffering).

### Raw Events View

Inspect every frame live as it arrives (event type, `id`, extracted token pill, raw JSON payload, delta timing such as `+80 ms`, and wall-clock timestamp) with live filtering, **Following** auto-scroll, **Copy**, **Clear**, and clean **Disconnect / Reconnect** (supporting `Last-Event-ID`).

![Specly live SSE Raw Events stream showing AI tokens over SwiftNIO](images/sse-raw-events.png)

### Combined Text View (AI / LLM Streaming)

Switch to **Combined Text** to view the assembled assistant output in real time. Specly automatically extracts token deltas from:

- **OpenAI Chat Completions** (`choices[].delta.content`) & `[DONE]` sentinel
- **OpenAI Responses API** (`delta` / `output_text.delta`)
- **Anthropic Messages** (`content_block_delta` / `delta.text`)
- **Google Gemini** (`candidates[].content.parts[].text`)

![Specly SSE Combined Text view assembling the streamed AI output](images/sse-combined-text.png)

---

## 3. WebSocket Workbench (`ws://` / `wss://`)

Toggle the protocol switch in the request header from **HTTP** to **WS** (or open a `ws://` / `wss://` URL) to launch the bidirectional WebSocket workbench:

- Full SwiftNIO WebSocket client supporting `ws://` and `wss://` with TLS SNI and custom handshake headers.
- Live status bar (`Connected` / `Disconnected`), **Ping** button, **Disconnect** control, handshake status/latency (`101 · 3 ms`), and message filters (**All**, **Received**, **Sent**, search).
- Bottom composer supporting **Text** and **JSON** modes with 1-click **Format** and **`⌘↩`** to send frames.

![Specly WebSocket workbench connected to a live echo server](images/websocket-workbench.png)

---

Next: [**Pre & Post Scripts →**](scripts.md)
