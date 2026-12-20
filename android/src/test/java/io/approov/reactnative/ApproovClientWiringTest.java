package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import android.content.res.AssetManager;

import com.facebook.react.bridge.ReactApplicationContext;
import com.facebook.react.modules.network.NetworkingModule;
import com.facebook.react.modules.network.OkHttpClientProvider;

import java.io.File;
import java.io.IOException;
import java.lang.reflect.Field;
import java.nio.file.Files;

import okhttp3.Cache;
import okhttp3.Interceptor;
import okhttp3.OkHttpClient;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * The pinning interceptor must be the first network interceptor. It removes Approov headers from
 * a redirect to another origin, so a logging or inspection interceptor added by another SDK must
 * only ever see the request after that. Also covers what a client built before a React Native
 * reload holds on to. Runs without the mini-SDK.
 */
public class ApproovClientWiringTest {
    private ApproovService service;
    private ReactApplicationContext context;

    private static Field field(Class<?> cls, String... names) throws NoSuchFieldException {
        for (String name : names) {
            try {
                Field f = cls.getDeclaredField(name);
                f.setAccessible(true);
                return f;
            } catch (NoSuchFieldException ignore) {
                // try the next name
            }
        }
        throw new NoSuchFieldException(cls.getName());
    }

    private static void resetReactNative() throws Exception {
        field(NetworkingModule.class, "customClientBuilder", "mCustomClientBuilder").set(null, null);
        field(OkHttpClientProvider.class, "factory", "sFactory").set(null, null);
        field(OkHttpClientProvider.class, "client", "sClient").set(null, null);
        // the HTTP cache is one per process; each test starts without it
        Field httpCache = field(ApproovService.class, "httpCache");
        Cache cache = (Cache) httpCache.get(null);
        if (cache != null)
            cache.close();
        httpCache.set(null, null);
    }

    @Before
    public void setUp() throws Exception {
        field(ApproovService.class, "isInitialized").set(null, false);
        field(ApproovService.class, "initialConfig").set(null, null);
        resetReactNative();
        context = mock(ReactApplicationContext.class);
        AssetManager assets = mock(AssetManager.class);
        when(context.getAssets()).thenReturn(assets);
        when(assets.open(anyString())).thenThrow(new IOException("no config"));
        service = new ApproovService(context);
    }

    @After
    public void tearDown() throws Exception {
        resetReactNative();
    }

    @Test
    public void pinningRunsBeforeOtherNetworkInterceptors() {
        Interceptor logger = chain -> chain.proceed(chain.request());
        OkHttpClient.Builder builder = new OkHttpClient.Builder().addNetworkInterceptor(logger);

        new ApproovClientBuilder(service, null).apply(builder);

        assertEquals(2, builder.networkInterceptors().size());
        assertTrue(builder.networkInterceptors().get(0) instanceof ApproovPinningInterceptor);
        assertSame(logger, builder.networkInterceptors().get(1));
    }

    @Test
    public void reapplyingKeepsOnePinningInterceptorInFront() {
        Interceptor logger = chain -> chain.proceed(chain.request());
        OkHttpClient.Builder builder = new OkHttpClient.Builder().addNetworkInterceptor(logger);
        ApproovClientBuilder approov = new ApproovClientBuilder(service, null);

        approov.apply(builder);
        approov.apply(builder);

        assertEquals(2, builder.networkInterceptors().size());
        assertTrue(builder.networkInterceptors().get(0) instanceof ApproovPinningInterceptor);
    }

    // creates a service and an interceptor for it, keeping only a weak reference to the service
    private ApproovInterceptor interceptorForReloadedService(java.lang.ref.WeakReference<ApproovService>[] old) {
        ApproovService first = new ApproovService(context);
        old[0] = new java.lang.ref.WeakReference<>(first);
        return new ApproovInterceptor(first);
    }

    @Test
    @SuppressWarnings("unchecked")
    public void clientBuiltBeforeAReloadUsesTheNewServiceAndDoesNotKeepTheOldOne() throws Exception {
        java.lang.ref.WeakReference<ApproovService>[] old = new java.lang.ref.WeakReference[1];
        ApproovInterceptor interceptor = interceptorForReloadedService(old);

        // a React Native reload creates a new service
        ApproovService reloaded = new ApproovService(context);
        assertTrue(old[0].get() == null || old[0].get().isSuperseded());
        assertSame("the interceptor works for the live service", reloaded, interceptor.service());

        for (int i = 0; (i < 50) && (old[0].get() != null); i++) {
            System.gc();
            Thread.sleep(20);
        }
        assertTrue("nothing may keep the replaced service (and its ReactContext) alive", old[0].get() == null);
    }

    // the builder a fetch() request runs through: the NetworkingModule's client from the
    // installed factory, then the registered per-request hook
    private static OkHttpClient.Builder requestBuilder() throws Exception {
        OkHttpClient.Builder builder = OkHttpClientProvider.createClient().newBuilder();
        Object hook = field(NetworkingModule.class, "customClientBuilder", "mCustomClientBuilder").get(null);
        ((com.facebook.react.modules.network.CustomClientBuilder) hook).apply(builder);
        return builder;
    }

    private ApproovService serviceWithCacheDirectory() throws Exception {
        File cacheDirectory = Files.createTempDirectory("approov-cache-test").toFile();
        cacheDirectory.deleteOnExit();
        when(context.getApplicationContext()).thenReturn(context);
        when(context.getCacheDir()).thenReturn(cacheDirectory);
        return new ApproovService(context);
    }

    @Test
    public void fetchRequestsGetAnHttpCacheWhenTheClientIsTheReactNativeDefault() throws Exception {
        serviceWithCacheDirectory();

        Cache cache = requestBuilder().build().cache();

        assertNotNull("a fetch() request must have the HTTP cache React Native gives it", cache);
        assertEquals(10L * 1024 * 1024, cache.maxSize());
        assertSame("one Cache instance for all requests", cache, requestBuilder().build().cache());
        assertNull("only fetch() requests get the cache, as in React Native",
                OkHttpClientProvider.createClient().cache());
    }

    @Test
    public void aSecondFetchOfACacheableResponseDoesNotReachTheServer() throws Exception {
        serviceWithCacheDirectory();
        OkHttpClient.Builder builder = requestBuilder();
        // leave out the Approov layers, which need an initialized SDK
        builder.interceptors().removeIf(ApproovClientBuilder::isApproovInterceptor);
        builder.networkInterceptors().removeIf(ApproovClientBuilder::isApproovInterceptor);
        OkHttpClient client = builder.build();

        try (okhttp3.mockwebserver.MockWebServer server = new okhttp3.mockwebserver.MockWebServer()) {
            server.enqueue(new okhttp3.mockwebserver.MockResponse()
                    .setHeader("Cache-Control", "max-age=60").setBody("cached"));
            server.enqueue(new okhttp3.mockwebserver.MockResponse().setBody("from the server again"));
            server.start();
            okhttp3.Request request = new okhttp3.Request.Builder().url(server.url("/resource")).build();

            for (int i = 0; i < 2; i++) {
                try (okhttp3.Response response = client.newCall(request).execute()) {
                    assertEquals("cached", response.body().string());
                }
            }

            assertEquals(1, server.getRequestCount());
        }
    }

    @Test
    public void fetchRequestsGetNoHttpCacheWhenAnotherFactoryBuiltTheClient() throws Exception {
        OkHttpClientProvider.setOkHttpClientFactory(() -> new OkHttpClient.Builder().build());
        serviceWithCacheDirectory();

        assertNull("a client from the app's own factory keeps its settings", requestBuilder().build().cache());
    }

    @Test
    public void aReloadKeepsOneHttpCacheAndTheRetiredHookAddsNone() throws Exception {
        serviceWithCacheDirectory();
        Object retiredHook = field(NetworkingModule.class, "customClientBuilder", "mCustomClientBuilder").get(null);
        Cache cache = requestBuilder().build().cache();

        // a React Native reload creates a new service, which retires the hook of the old one
        new ApproovService(context);

        assertSame(cache, requestBuilder().build().cache());
        OkHttpClient.Builder builder = OkHttpClientProvider.createClient().newBuilder();
        ((com.facebook.react.modules.network.CustomClientBuilder) retiredHook).apply(builder);
        assertNull(builder.build().cache());
    }

    @Test
    public void anHttpCacheFromAnEarlierCustomClientBuilderStays() throws Exception {
        Cache own = new Cache(Files.createTempDirectory("own-cache-test").toFile(), 1024);
        NetworkingModule.setCustomClientBuilder(builder -> builder.cache(own));
        serviceWithCacheDirectory();

        assertSame(own, requestBuilder().build().cache());
        own.close();
    }

    @Test
    public void everyServiceSharesOnePinningInterceptor() {
        assertSame(service.getPinningInterceptor(), new ApproovService(context).getPinningInterceptor());
    }

    @Test
    @SuppressWarnings("deprecation")
    public void deprecatedPinChangeApiStillCompilesAndIsCalledOnARefresh() {
        java.util.concurrent.atomic.AtomicInteger calls = new java.util.concurrent.atomic.AtomicInteger();
        ApproovService.PinChangeListener listener = calls::incrementAndGet;
        service.addPinChangeListener(listener);
        assertEquals(java.util.Collections.singletonList(listener), service.getPinChangeListeners());

        service.rebuildPins();
        assertEquals(1, calls.get());
        service.setEarliestNetworkRequestTime();
        assertEquals(0, service.getEarliestNetworkRequestTime());
        new ApproovClientBuilder(service, null).approovPinsUpdated();
    }
}
