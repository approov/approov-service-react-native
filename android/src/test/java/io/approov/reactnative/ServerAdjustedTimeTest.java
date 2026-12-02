package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.CALLS_REAL_METHODS;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;

import android.util.Log;

import com.criticalblue.approovsdk.Approov;
import com.facebook.react.bridge.Promise;
import com.facebook.react.bridge.WritableMap;

import io.approov.internal.reactnative.util.sig.SignatureBaseBuilder;
import io.approov.internal.reactnative.util.sig.SignatureParameters;

import java.lang.reflect.Field;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * Message signatures take their created and expires times from the server adjusted time of the
 * Approov SDK, and fall back to the device clock when it is not available. Runs without the mini-SDK.
 */
public class ServerAdjustedTimeTest {
    // a server adjusted time far from the device clock, so that the source of a time is clear
    private static final long SERVER_TIME_MS = 4_000_000_000_000L;

    private MockedStatic<Approov> sdk;

    private static Field field(String name) throws NoSuchFieldException {
        Field f = ApproovService.class.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    // sets the layer state: not initialized, initialized in bypass mode, or initialized with Approov enabled
    private static void setState(boolean initialized, String config) throws Exception {
        field("isInitialized").set(null, initialized);
        field("initialConfig").set(null, config);
    }

    @Before
    public void setUp() throws Exception {
        sdk = mockStatic(Approov.class);
        field("currentLogLevel").set(null, 2);
        ApproovService.resetSignatureClockFallbackForTesting();
    }

    @After
    public void tearDown() throws Exception {
        sdk.close();
        setState(false, null);
        field("currentLogLevel").set(null, 2);
        ApproovService.resetSignatureClockFallbackForTesting();
    }

    @Test
    public void signatureTimeIsTheServerAdjustedTimeWhenApproovIsEnabled() throws Exception {
        setState(true, "config");
        sdk.when(Approov::getServerAdjustedCurrentTimeMS).thenReturn(SERVER_TIME_MS);

        assertEquals(SERVER_TIME_MS, ApproovService.signatureTimeMillis());
    }

    @Test
    public void createdAndExpiresTakeTheServerAdjustedTime() throws Exception {
        setState(true, "config");
        sdk.when(Approov::getServerAdjustedCurrentTimeMS).thenReturn(SERVER_TIME_MS);
        Request request = new Request.Builder().url("https://api.example.com/p")
            .header("Approov-Token", "token").build();
        ApproovRequestMutations changes = new ApproovRequestMutations();
        changes.setTokenHeaderKey("Approov-Token");

        SignatureParameters params = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
            .buildSignatureParameters(new ApproovDefaultMessageSigning.OkHttpComponentProvider(request), changes);

        assertEquals(Long.valueOf(SERVER_TIME_MS / 1000), params.getCreated());
        assertEquals(Long.valueOf((SERVER_TIME_MS / 1000) + 15), params.getExpires());
    }

    private static void assertDeviceClock(long time, long before) {
        assertTrue("device clock expected, got " + time,
            (time >= before) && (time <= System.currentTimeMillis()));
    }

    @Test
    public void signatureTimeIsTheDeviceClockWhenApproovIsNotEnabled() throws Exception {
        sdk.when(Approov::getServerAdjustedCurrentTimeMS).thenReturn(SERVER_TIME_MS);
        long before = System.currentTimeMillis();

        setState(false, null);
        assertDeviceClock(ApproovService.signatureTimeMillis(), before);
        setState(true, "");
        assertDeviceClock(ApproovService.signatureTimeMillis(), before);
        sdk.verify(Approov::getServerAdjustedCurrentTimeMS, never());
    }

    @Test
    public void signatureTimeIsTheDeviceClockWhenTheServerTimeIsNotAvailable() throws Exception {
        setState(true, "config");
        long before = System.currentTimeMillis();

        sdk.when(Approov::getServerAdjustedCurrentTimeMS).thenReturn(0L);
        assertDeviceClock(ApproovService.signatureTimeMillis(), before);
        sdk.when(Approov::getServerAdjustedCurrentTimeMS).thenThrow(new IllegalStateException("not ready"));
        assertDeviceClock(ApproovService.signatureTimeMillis(), before);
    }

    @Test
    public void theDeviceClockIsReportedOnceAsAWarning() throws Exception {
        setState(false, null);
        try (MockedStatic<Log> log = mockStatic(Log.class)) {
            ApproovService.signatureTimeMillis();
            ApproovService.signatureTimeMillis();
            log.verify(() -> Log.w(eq("ApproovService"), anyString()), times(1));
        }
    }

    @Test
    public void defaultPortsAreNotPartOfTheTargetUri() throws Exception {
        setState(false, null);
        ApproovRequestMutations changes = new ApproovRequestMutations();
        changes.setTokenHeaderKey("Approov-Token");
        String[][] cases = {
            { "https://host:443/p", "https://host/p" },
            { "http://host:80/p", "http://host/p" },
        };
        for (String[] item : cases) {
            Request request = new Request.Builder().url(item[0]).header("Approov-Token", "token").build();
            ApproovDefaultMessageSigning.OkHttpComponentProvider provider =
                new ApproovDefaultMessageSigning.OkHttpComponentProvider(request);
            assertEquals(item[1], provider.getTargetUri());
            SignatureParameters params = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
                .buildSignatureParameters(provider, changes);
            String base = new SignatureBaseBuilder(params, provider).createSignatureBase();
            assertTrue(base, base.contains("\"@target-uri\": " + item[1] + "\n"));
        }
    }

    private static ApproovService service() {
        return mock(ApproovService.class, CALLS_REAL_METHODS);
    }

    @Test
    public void reactMethodResolvesTheServerAdjustedTime() throws Exception {
        setState(true, "config");
        sdk.when(Approov::getServerAdjustedCurrentTimeMS).thenReturn(SERVER_TIME_MS);
        Promise promise = mock(Promise.class);

        service().getServerAdjustedCurrentTimeMS(promise);

        verify(promise).resolve((double) SERVER_TIME_MS);
    }

    @Test
    public void reactMethodRejectsWhenTheSdkFails() throws Exception {
        setState(true, "config");
        sdk.when(Approov::getServerAdjustedCurrentTimeMS).thenThrow(new IllegalArgumentException("sdk failure"));
        Promise promise = mock(Promise.class);

        service().getServerAdjustedCurrentTimeMS(promise);

        verify(promise).reject(eq("getServerAdjustedCurrentTimeMS"), anyString(), any(WritableMap.class));
        verify(promise, never()).resolve(any());
    }

    @Test
    public void reactMethodRejectsBeforeInitialize() throws Exception {
        setState(false, null);
        Promise promise = mock(Promise.class);

        service().getServerAdjustedCurrentTimeMS(promise);

        verify(promise).reject(eq("getServerAdjustedCurrentTimeMS"), anyString(), any(WritableMap.class));
        verify(promise, never()).resolve(any());
        sdk.verify(Approov::getServerAdjustedCurrentTimeMS, never());
    }

    @Test
    public void reactMethodRejectsInBypassMode() throws Exception {
        setState(true, "");
        Promise promise = mock(Promise.class);

        service().getServerAdjustedCurrentTimeMS(promise);

        verify(promise).reject(eq("getServerAdjustedCurrentTimeMS"), anyString(), any(WritableMap.class));
        verify(promise, never()).resolve(any());
        sdk.verify(Approov::getServerAdjustedCurrentTimeMS, never());
    }
}
