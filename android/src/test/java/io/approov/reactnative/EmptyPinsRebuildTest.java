package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.util.Log;

import com.criticalblue.approovsdk.Approov;

import java.io.IOException;
import java.lang.reflect.Field;
import java.util.Collections;
import java.util.List;
import java.util.Map;

import javax.net.ssl.SSLPeerUnverifiedException;

import okhttp3.CertificatePinner;
import okhttp3.CipherSuite;
import okhttp3.Connection;
import okhttp3.Handshake;
import okhttp3.Interceptor;
import okhttp3.Protocol;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.ResponseBody;
import okhttp3.TlsVersion;
import okhttp3.tls.HeldCertificate;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * The SDK may provide no pins until a token has been fetched for the installation, so an empty pin
 * set is built again before each connection check, until it has pins and not afterwards. If the SDK
 * cannot give the pins, the connection relies on OS trust, as a host with no pins does, and one
 * error names the host and the cause, never a pin. Runs without the mini-SDK.
 */
public class EmptyPinsRebuildTest {
    private static final String HOST = "api.example.com";

    private MockedStatic<Approov> sdk;
    private ApproovService service;
    private ApproovService previousLatest;
    private HeldCertificate served;
    private HeldCertificate other;

    private static Field latestField() throws Exception {
        Field field = ApproovService.class.getDeclaredField("latestService");
        field.setAccessible(true);
        return field;
    }

    @Before
    public void setUp() throws Exception {
        sdk = mockStatic(Approov.class);
        service = mock(ApproovService.class);
        when(service.isApproovEnabled()).thenReturn(true);
        previousLatest = (ApproovService) latestField().get(null);
        latestField().set(null, service);
        served = new HeldCertificate.Builder().commonName(HOST).build();
        other = new HeldCertificate.Builder().commonName("other").build();
    }

    @After
    public void tearDown() throws Exception {
        latestField().set(null, previousLatest);
        sdk.close();
    }

    // a chain for an HTTPS request to the host over a connection that presents the served certificate
    private Interceptor.Chain chain() throws IOException {
        Connection connection = mock(Connection.class);
        when(connection.protocol()).thenReturn(Protocol.HTTP_2);
        when(connection.handshake()).thenReturn(Handshake.get(TlsVersion.TLS_1_3, CipherSuite.TLS_AES_128_GCM_SHA256,
                Collections.singletonList(served.certificate()), Collections.emptyList()));
        Request request = new Request.Builder().url("https://" + HOST + "/").build();
        Interceptor.Chain chain = mock(Interceptor.Chain.class);
        when(chain.request()).thenReturn(request);
        when(chain.connection()).thenReturn(connection);
        when(chain.proceed(any())).thenReturn(new Response.Builder().request(request).protocol(Protocol.HTTP_2)
                .code(200).message("OK").body(ResponseBody.create("ok", null)).build());
        return chain;
    }

    // the SDK pin set naming the host with a pin of the given certificate
    private static Map<String, List<String>> pinsFor(HeldCertificate certificate) {
        String pin = CertificatePinner.pin(certificate.certificate()).substring("sha256/".length());
        return Collections.singletonMap(HOST, Collections.singletonList(pin));
    }

    @Test
    public void emptyPinsAreBuiltAgainUntilThereArePins() throws Exception {
        ApproovPinningInterceptor pinning = new ApproovPinningInterceptor();
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(Collections.emptyMap());

        // no configuration yet: the connection goes out on OS trust
        Interceptor.Chain first = chain();
        pinning.intercept(first);
        verify(first, times(1)).proceed(any());
        sdk.verify(() -> Approov.getPins("public-key-sha256"), times(1));

        // the first token fetch delivered the pins, here ones the server does not match
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(pinsFor(other));
        Interceptor.Chain second = chain();
        assertThrows(SSLPeerUnverifiedException.class, () -> pinning.intercept(second));
        verify(second, never()).proceed(any());
        sdk.verify(() -> Approov.getPins("public-key-sha256"), times(2));

        // once there are pins they are not built again for each connection
        assertThrows(SSLPeerUnverifiedException.class, () -> pinning.intercept(chain()));
        sdk.verify(() -> Approov.getPins("public-key-sha256"), times(2));
        assertEquals(1, pinning.getCertificatePinner().getPins().size());
    }

    @Test
    public void matchingPinsDeliveredLaterAreApplied() throws Exception {
        ApproovPinningInterceptor pinning = new ApproovPinningInterceptor();
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(pinsFor(served));
        Interceptor.Chain chain = chain();
        pinning.intercept(chain);
        verify(chain, times(1)).proceed(any());
        assertTrue(!pinning.getCertificatePinner().getPins().isEmpty());
    }

    @Test
    public void theSdkPinsAreReadOutsideTheServiceLock() throws Exception {
        // the JS thread takes the service monitor, so a slow SDK call must not hold it
        ApproovPinningInterceptor pinning = new ApproovPinningInterceptor();
        Map<String, List<String>> pins = pinsFor(served);
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenAnswer(invocation -> {
            if (Thread.holdsLock(service))
                throw new AssertionError("the pins were read holding the service lock");
            return pins;
        });
        Interceptor.Chain chain = chain();
        pinning.intercept(chain);
        verify(chain, times(1)).proceed(any());
    }

    // checks the connection proceeds on OS trust with exactly one error naming the host and the cause
    private void assertProceedsOnOsTrust(Throwable cause) throws Exception {
        try (MockedStatic<Log> log = mockStatic(Log.class)) {
            ApproovPinningInterceptor pinning = new ApproovPinningInterceptor();
            Interceptor.Chain chain = chain();
            pinning.intercept(chain);
            verify(chain, times(1)).proceed(any());
            assertTrue(pinning.getCertificatePinner().getPins().isEmpty());
            log.verify(() -> Log.e(eq("ApproovService"), argThat((String msg) -> msg.contains(HOST)
                    && msg.contains(cause.getClass().getName()))), times(1));
            String pin = CertificatePinner.pin(served.certificate());
            log.verify(() -> Log.e(any(), argThat((String msg) -> msg.contains(pin.substring("sha256/".length())))),
                    never());
        }
    }

    @Test
    public void pinsDeliveredLaterNotifyThePinChangeListeners() throws Exception {
        ApproovPinningInterceptor pinning = new ApproovPinningInterceptor();
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(Collections.emptyMap());
        pinning.intercept(chain());
        verify(service, never()).notifyPinChangeListeners();
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(pinsFor(served));
        pinning.intercept(chain());
        verify(service, times(1)).notifyPinChangeListeners();
        pinning.intercept(chain());
        verify(service, times(1)).notifyPinChangeListeners();
    }

    @Test
    public void aFailedPinReadIsLoggedAsAnErrorOnceUntilAReadSucceeds() throws Exception {
        Field level = ApproovService.class.getDeclaredField("currentLogLevel");
        level.setAccessible(true);
        Object previousLevel = level.get(null);
        level.set(null, ApproovService.LOG_DEBUG);
        try (MockedStatic<Log> log = mockStatic(Log.class)) {
            ApproovPinningInterceptor pinning = new ApproovPinningInterceptor();
            sdk.when(() -> Approov.getPins("public-key-sha256")).thenThrow(new IllegalStateException("sdk failure"));
            pinning.intercept(chain());
            pinning.intercept(chain());
            pinning.intercept(chain());
            log.verify(() -> Log.e(eq("ApproovService"), argThat((String msg) -> msg.contains("pins could not be read"))),
                    times(1));
            log.verify(() -> Log.d(eq("ApproovService"), argThat((String msg) -> msg.contains("pins could not be read"))),
                    times(2));

            // a read that succeeds, with no pins yet, resets it, so the next failure is an error again
            sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(Collections.emptyMap());
            pinning.intercept(chain());
            sdk.when(() -> Approov.getPins("public-key-sha256")).thenThrow(new IllegalStateException("sdk failure"));
            pinning.intercept(chain());
            log.verify(() -> Log.e(eq("ApproovService"), argThat((String msg) -> msg.contains("pins could not be read"))),
                    times(2));
        } finally {
            level.set(null, previousLevel);
        }
    }

    @Test
    public void pinsThatCannotBeReadRelyOnOsTrust() throws Exception {
        IllegalStateException cause = new IllegalStateException("sdk failure");
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenThrow(cause);
        assertProceedsOnOsTrust(cause);
    }

    @Test
    public void noPinSetFromTheSdkReliesOnOsTrust() throws Exception {
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(null);
        assertProceedsOnOsTrust(new NullPointerException());
    }
}
