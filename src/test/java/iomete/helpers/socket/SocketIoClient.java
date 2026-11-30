package iomete.helpers.socket;

import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.WebSocket;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.TimeUnit;

// Joins a socket.io namespace over a websocket, the way the console does. Karate has no
// websocket step, so features call it through Java.type.
public final class SocketIoClient {

    private static final Duration TIMEOUT = Duration.ofSeconds(30);

    private SocketIoClient() {}

    // Returns the server's reply to the namespace connect: "40<ns>,{...}" or "44<ns>,{...}".
    public static String join(String baseUrl, String namespace, String token, String domain)
            throws Exception {
        String url =
                baseUrl.replaceFirst("^http", "ws")
                        + "/socket.io/?EIO=4&transport=websocket&domain="
                        + URLEncoder.encode(domain, StandardCharsets.UTF_8);
        String connect = "40" + namespace + ",{\"token\":\"Bearer " + token + "\"}";

        CompletableFuture<String> reply = new CompletableFuture<>();
        WebSocket.Listener listener =
                new WebSocket.Listener() {
                    // a message can arrive in several chunks
                    private final StringBuilder chunks = new StringBuilder();

                    @Override
                    public CompletionStage<?> onText(
                            WebSocket socket, CharSequence data, boolean last) {
                        chunks.append(data);
                        if (!last) {
                            socket.request(1);
                            return null;
                        }

                        String packet = chunks.toString();
                        chunks.setLength(0);
                        if (packet.startsWith("0")) {
                            socket.sendText(connect, true);
                        } else if (packet.startsWith("40" + namespace)
                                || packet.startsWith("44" + namespace)) {
                            reply.complete(packet);
                        }

                        socket.request(1);
                        return null;
                    }

                    @Override
                    public void onError(WebSocket socket, Throwable error) {
                        reply.completeExceptionally(error);
                    }

                    @Override
                    public CompletionStage<?> onClose(WebSocket socket, int code, String reason) {
                        reply.complete("closed before the namespace answered: " + code + " " + reason);
                        return null;
                    }
                };

        try (HttpClient client = HttpClient.newBuilder().connectTimeout(TIMEOUT).build()) {
            WebSocket socket =
                    client.newWebSocketBuilder()
                            .connectTimeout(TIMEOUT)
                            .buildAsync(URI.create(url), listener)
                            .get(TIMEOUT.toSeconds(), TimeUnit.SECONDS);

            try {
                return reply.get(TIMEOUT.toSeconds(), TimeUnit.SECONDS);
            } finally {
                socket.abort();
            }
        }
    }
}
