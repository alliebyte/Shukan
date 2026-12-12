// SPDX-License-Identifier: MPL-2.0
// Shūkan: where the host's OkHttp client switches its transport to URLSession (shukan.host.network).
package shukan.host.network;

import java.io.IOException;
import java.io.InterruptedIOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;

import eu.kanade.tachiyomi.network.ImageProgressInterceptor;
import shukan.host.web.Clearances;

import okhttp3.Interceptor;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import okio.Timeout;
import okhttp3.internal.cache.CacheInterceptor;
import okhttp3.internal.connection.ConnectInterceptor;
import okhttp3.internal.connection.RealCall;
import okhttp3.internal.http.BridgeInterceptor;
import okhttp3.internal.http.CallServerInterceptor;
import okhttp3.internal.http.RealInterceptorChain;
import okhttp3.internal.http.RetryAndFollowUpInterceptor;

/**
 * The first application interceptor of the host's client (NetworkHelper), and so of every client an
 * extension derives from it with {@code newBuilder()}.
 *
 * <p>OkHttp 5.5.0 runs a call through one list: the client's interceptors, then its own
 * RetryAndFollowUpInterceptor (redirects, retries, authenticators), BridgeInterceptor (cookie jar, default
 * headers, gzip), CacheInterceptor, ConnectInterceptor (Java sockets and TLS), the client's network
 * interceptors and CallServerInterceptor (HTTP/1.1 or HTTP/2 framing on the socket). URLSession is an
 * HTTP transport, not a socket, so it can only replace the last part. This interceptor therefore runs
 * the same call through the same list, built from the same OkHttp classes and the same chain settings,
 * with {@link UrlSessionStage} inserted before ConnectInterceptor. The stage either answers the exchange through URLSession
 * or calls {@code proceed}, which reaches ConnectInterceptor and CallServerInterceptor as before.
 * Everything above the exchange (extension interceptors, redirects, cookies, header handling, retries)
 * is OkHttp's own code in both cases. The host-owned image progress interceptor wraps the response at
 * either exchange boundary. In Java it still runs after ConnectInterceptor. For a site with a Cloudflare
 * clearance, which only answers over URLSession, a client's other network interceptors run in the routed
 * list just before the stage (they see {@code chain.connection() == null}).
 *
 * <p>URLSession is used when it was asked for, and otherwise only for hosts with a Cloudflare clearance
 * (HttpTransport.urlSessionFor). A call that starts on Java's sockets but could be routed is marked
 * ({@link RerouteAvailable}); when a web view passes the site's Cloudflare check during it, the Cloudflare
 * interceptor throws {@link Reroute} and the call is started again here through URLSession.
 *
 * <p>The call keeps OkHttp's own, unchanged list when URLSession is off or missing, for WebSocket calls,
 * for clients with extension-supplied network interceptors (they would see {@code chain.connection() == null}), and for
 * clients whose connection settings differ from the host's (an extension's own DNS, proxy, socket
 * factory, TLS settings, certificate pins, connection specs or protocols: those only mean something to
 * Java's sockets). Settings an interceptor changes on the chain itself ({@code chain.withX}) are checked
 * again by the stage just before it would send, and keep that exchange on Java. Clients an extension
 * builds from scratch never pass here.
 *
 * <p>OkHttp's call timeout ends with the response head when no Java connection is open, so the stage
 * enforces a deadline captured at routing entry until the body is read, closed or cancelled.
 *
 * <p>This uses OkHttp's internal classes, so it is compiled against the exact OkHttp version the host
 * pins (5.5.0); an OkHttp update has to check this class again.
 */
public final class UrlSessionRouting implements Interceptor {
    private volatile Defaults defaults;

    /** Records the host client's connection settings: only clients that keep them use URLSession. */
    public void adopt(OkHttpClient client) {
        defaults = new Defaults(client);
    }

    /**
     * Thrown by the Cloudflare interceptor after a web view passed a site's check while this call was on
     * Java's sockets: the routing interceptor, which let the call through with {@link RerouteAvailable},
     * starts it again through URLSession. Never escapes a call that was not marked.
     */
    // An InterruptedIOException that is not a SocketTimeoutException, so OkHttp's
    // RetryAndFollowUpInterceptor does not retry it on Java's sockets when the Cloudflare interceptor
    // runs among the network interceptors.
    public static final class Reroute extends InterruptedIOException {
        public Reroute() {
            super("Cloudflare clearance: repeat the exchange through URLSession");
        }
    }

    /** Marks requests in the routed list after BridgeInterceptor. */
    public static final class AfterBridge {
        static final AfterBridge INSTANCE = new AfterBridge();

        private AfterBridge() {
        }
    }

    /** Marks a request on Java's sockets whose call the routing interceptor can still move to URLSession. */
    public static final class RerouteAvailable {
        static final RerouteAvailable INSTANCE = new RerouteAvailable();

        private RerouteAvailable() {
        }
    }

    /** Whether the call carrying {@code request} may throw {@link Reroute}. */
    public static boolean canReroute(Request request) {
        return request.tag(RerouteAvailable.class) != null;
    }

    /** Whether {@code request} is in the routed list after BridgeInterceptor (its cookies already set). */
    public static boolean afterBridge(Request request) {
        return request.tag(AfterBridge.class) != null;
    }

    @Override
    public Response intercept(Chain chain) throws IOException {
        if (HttpTransport.urlSessionFor(chain.request().url())) {
            Response routed = route(chain, false);
            if (routed != null) {
                return routed;
            }
        }
        if (!routable(chain)) {
            return chain.proceed(chain.request());
        }
        Request marked = chain.request().newBuilder().tag(RerouteAvailable.class, RerouteAvailable.INSTANCE).build();
        try {
            return chain.proceed(marked);
        } catch (Reroute reroute) {
            // A site this call reached (it or a redirect's target) now has a clearance.
            Response routed = route(chain, true);
            if (routed == null) {
                throw new IOException("Cloudflare clearance could not be used", reroute);
            }
            return routed;
        }
    }

    /** Whether {@link #route} would build the URLSession chain for this call (ignoring the setting). */
    private boolean routable(Chain chain) {
        if (!(chain instanceof RealInterceptorChain)) {
            return false;
        }
        RealInterceptorChain real = (RealInterceptorChain) chain;
        RealCall call = real.getCall$okhttp();
        OkHttpClient client = call.getClient();
        Defaults settings = defaults;
        // Marking only matters once the site has a clearance, when any network interceptors are run.
        if (!routableNetwork(client.networkInterceptors(), true)) {
            return false;
        }
        if (call.getForWebSocket() || settings == null || !settings.matches(client, chain)) {
            return false;
        }
        int self = client.interceptors().indexOf(this);
        return self == 0 || (self > 0 && deadline(call) == 0L);
    }

    /**
     * Runs the call through the list with the URLSession stage; null when it cannot. {@code cleared}: a
     * site the call reaches has a Cloudflare clearance.
     */
    private Response route(Chain chain, boolean cleared) throws IOException {
        if (!(chain instanceof RealInterceptorChain)) {
            return null;
        }
        RealInterceptorChain real = (RealInterceptorChain) chain;
        RealCall call = real.getCall$okhttp();
        OkHttpClient client = call.getClient();
        Defaults settings = defaults;
        List<Interceptor> network = client.networkInterceptors();
        if (!routableNetwork(network, cleared || Clearances.INSTANCE.has(real.request().url()))) {
            return null;
        }
        ImageProgressInterceptor progress = null;
        List<Interceptor> beforeStage = new ArrayList<>();
        for (Interceptor interceptor : network) {
            if (interceptor instanceof ImageProgressInterceptor) {
                progress = (ImageProgressInterceptor) interceptor;
            } else {
                beforeStage.add(interceptor);
            }
        }
        network = progress == null ? List.of() : List.of(progress);
        if (call.getForWebSocket() || settings == null || !settings.matches(client, chain)) {
            return null;
        }
        List<Interceptor> application = client.interceptors();
        int self = -1;
        for (int index = 0; index < application.size(); index++) {
            if (application.get(index) == this) {
                self = index;
                break;
            }
        }
        if (self < 0) {
            return null;
        }
        long deadline = deadline(call);
        if (self != 0 && deadline != 0L) {
            // OkHttp entered its timeout before earlier interceptors, whose elapsed time is unavailable here.
            return null;
        }
        UrlSessionStage stage = new UrlSessionStage(chainNow -> settings.matches(client, chainNow), deadline, progress);
        List<Interceptor> interceptors = new ArrayList<>(application.subList(self + 1, application.size()));
        interceptors.add(stage.getEncodingProbe());
        interceptors.add(new RetryAndFollowUpInterceptor());
        interceptors.add(new BridgeInterceptor());
        interceptors.add(new CacheInterceptor());
        if (!beforeStage.isEmpty()) {
            interceptors.add(next -> next.proceed(next.request().newBuilder().tag(AfterBridge.class, AfterBridge.INSTANCE).build()));
            interceptors.addAll(beforeStage);
        }
        interceptors.add(stage);
        interceptors.add(ConnectInterceptor.INSTANCE);
        interceptors.addAll(network);
        interceptors.add(CallServerInterceptor.INSTANCE);
        RealInterceptorChain rebuilt = new RealInterceptorChain(
                call, interceptors, 0, null, real.request(),
                real.connectTimeoutMillis(), real.readTimeoutMillis(), real.writeTimeoutMillis(),
                real.getAuthenticator(), real.getCache(), real.getCertificatePinner(), real.getConnectionPool(),
                real.getCookieJar(), real.getDns(), real.getHostnameVerifier(), real.getProxy(),
                real.getProxyAuthenticator(), real.getProxySelector(), real.getRetryOnConnectionFailure(),
                real.getSocketFactory(), real.getSslSocketFactoryOrNull(), real.getX509TrustManagerOrNull(),
                real.getCertificateChainCleaner());
        return rebuilt.proceed(real.request());
    }

    /**
     * Network interceptors the routed list can run: the host's image progress one, and for a site with a
     * clearance ({@code cleared}) any others.
     */
    private static boolean routableNetwork(List<Interceptor> network, boolean cleared) {
        int progress = 0;
        for (Interceptor interceptor : network) {
            if (interceptor instanceof ImageProgressInterceptor) {
                progress++;
            } else if (!cleared) {
                return false;
            }
        }
        return progress <= 1;
    }

    /** Deadline captured at routing entry (System.nanoTime()), or zero if there is no timeout. */
    private static long deadline(RealCall call) {
        Timeout timeout = call.timeout();
        long nanos = timeout.timeoutNanos();
        long deadline = 0;
        if (nanos > 0) {
            deadline = System.nanoTime() + nanos;
        }
        if (timeout.hasDeadline() && (deadline == 0 || timeout.deadlineNanoTime() - deadline < 0)) {
            deadline = timeout.deadlineNanoTime();
        }
        return deadline == 0 && (nanos > 0 || timeout.hasDeadline()) ? 1 : deadline;
    }

    /** The host client's connection-level settings, which derived clients share by identity. */
    private static final class Defaults {
        private final Object sslSocketFactory;
        private final Object trustManager;
        private final Object hostnameVerifier;
        private final Object dns;
        private final Object proxy;
        private final Object proxySelector;
        private final Object authenticator;
        private final Object proxyAuthenticator;
        private final Object socketFactory;
        private final Object connectionSpecs;
        private final Object protocols;
        private final int connectTimeoutMillis;

        Defaults(OkHttpClient client) {
            sslSocketFactory = client.sslSocketFactory();
            trustManager = client.x509TrustManager();
            hostnameVerifier = client.hostnameVerifier();
            dns = client.dns();
            proxy = client.proxy();
            proxySelector = client.proxySelector();
            authenticator = client.authenticator();
            proxyAuthenticator = client.proxyAuthenticator();
            socketFactory = client.socketFactory();
            connectionSpecs = client.connectionSpecs();
            protocols = client.protocols();
            connectTimeoutMillis = client.connectTimeoutMillis();
        }

        boolean matches(OkHttpClient client, Interceptor.Chain chain) {
            return chain.connectTimeoutMillis() == connectTimeoutMillis
                    && chain.getSslSocketFactoryOrNull() == sslSocketFactory
                    && chain.getX509TrustManagerOrNull() == trustManager
                    && chain.getHostnameVerifier() == hostnameVerifier
                    && chain.getDns() == dns
                    && Objects.equals(chain.getProxy(), proxy)
                    && chain.getProxySelector() == proxySelector
                    && chain.getAuthenticator() == authenticator
                    && chain.getProxyAuthenticator() == proxyAuthenticator
                    && chain.getSocketFactory() == socketFactory
                    && chain.getCertificatePinner().getPins().isEmpty()
                    && client.connectionSpecs().equals(connectionSpecs)
                    && client.protocols().equals(protocols);
        }
    }
}
