# HTTP timeouts

Keep the default connection timeout for slow responses. Give the request enough time to finish.

```swift
let request = HTTPClientRequest(url: "https://api.example.com/orders/export")
let response = try await HTTPClient.plain.send(request, timeout: .seconds(120))
let orders = try await response.data()
```

The client has 10 seconds to acquire a connection. If that takes 3 seconds, the server and the body download
have 117 seconds left between them. Without a request deadline, the client can wait indefinitely for the response.
AsyncHTTPClient's `HTTPClient.shared` has a 90-second read timeout, so a long pause can end the request early.

The pool can keep opening a connection after the request that needed it has expired. A finite connection timeout
lets the pool discard a stalled handshake so the next request can open a fresh connection. With
`HTTPClient.plain(connectTimeout: nil)`, a stalled handshake can hold up later requests even if each has a deadline.

## Which limit expired?

`HTTPClient.isTimeout(error)` recognizes these `HTTPClientError` values.

| Error | What timed out |
| --- | --- |
| `.connectTimeout` | Opening a connection, which can include TLS on Apple platforms |
| `.tlsHandshakeTimeout` | Completing the TLS handshake |
| `.getConnectionFromPoolTimeout` | Waiting for a connection to become available |
| `.httpProxyHandshakeTimeout`, `.socksHandshakeTimeout` | Connecting through a proxy |
| `.deadlineExceeded` | The whole request, possibly while reading the body |

Before repeating a request that changes data, check whether the server could have acted on it.
For example, a server may have created an order before the client timed out reading the confirmation.
`HTTPClient.isConnectionFailure(error)` identifies failures such as a refused connection or failed name lookup
where the request never reached the server.
