package io.approov.reactnative;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.contains;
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

import java.lang.reflect.Field;
import java.util.concurrent.atomic.AtomicBoolean;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * getAccountMessageSignature gives the account signature of a message. getMessageSignature is its
 * deprecated alias, which gives the same signature and logs one warning per process. Runs without the
 * mini-SDK.
 */
public class AccountMessageSignatureTest {
    private MockedStatic<Approov> sdk;

    private static Field field(String name) throws NoSuchFieldException {
        Field f = ApproovService.class.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    private static void setState(boolean initialized, String config) throws Exception {
        field("isInitialized").set(null, initialized);
        field("initialConfig").set(null, config);
    }

    private static ApproovService service() {
        return mock(ApproovService.class, CALLS_REAL_METHODS);
    }

    @Before
    public void setUp() throws Exception {
        sdk = mockStatic(Approov.class);
        field("currentLogLevel").set(null, 2);
        ((AtomicBoolean) field("messageSignatureDeprecationLogged").get(null)).set(false);
    }

    @After
    public void tearDown() throws Exception {
        sdk.close();
        setState(false, null);
        ((AtomicBoolean) field("messageSignatureDeprecationLogged").get(null)).set(false);
    }

    @Test
    public void theAccountSignatureIsResolved() throws Exception {
        setState(true, "config");
        sdk.when(() -> Approov.getMessageSignature("message")).thenReturn("signature");
        Promise promise = mock(Promise.class);

        service().getAccountMessageSignature("message", promise);

        verify(promise).resolve("signature");
    }

    @Test
    public void theAccountSignatureIsRejectedInBypassMode() throws Exception {
        setState(true, "");
        Promise promise = mock(Promise.class);

        service().getAccountMessageSignature("message", promise);

        verify(promise).reject(eq("getAccountMessageSignature"), anyString(), any(WritableMap.class));
        verify(promise, never()).resolve(any());
        sdk.verify(() -> Approov.getMessageSignature(anyString()), never());
    }

    @Test
    @SuppressWarnings("deprecation")
    public void theDeprecatedAliasGivesTheSameSignatureAndWarnsOnce() throws Exception {
        setState(true, "config");
        sdk.when(() -> Approov.getMessageSignature("message")).thenReturn("signature");
        try (MockedStatic<Log> log = mockStatic(Log.class)) {
            Promise first = mock(Promise.class);
            Promise second = mock(Promise.class);

            service().getMessageSignature("message", first);
            service().getMessageSignature("message", second);

            verify(first).resolve("signature");
            verify(second).resolve("signature");
            log.verify(() -> Log.w(anyString(), contains("getMessageSignature is deprecated")), times(1));
        }
    }

    @Test
    @SuppressWarnings("deprecation")
    public void theDeprecatedAliasRejectsWithItsOwnName() throws Exception {
        setState(true, "");
        Promise promise = mock(Promise.class);

        service().getMessageSignature("message", promise);

        verify(promise).reject(eq("getMessageSignature"), anyString(), any(WritableMap.class));
        verify(promise, never()).resolve(any());
    }
}
