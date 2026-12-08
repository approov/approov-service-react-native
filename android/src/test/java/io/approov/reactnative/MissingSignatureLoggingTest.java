package io.approov.reactnative;

import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.contains;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;

import android.util.Log;

import java.lang.reflect.Field;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * A signature that cannot be produced is logged once per process at a visible level, and at debug level after
 * that, for each kind. The request is signed with the other signature, or goes unsigned. Runs without the
 * mini-SDK.
 */
public class MissingSignatureLoggingTest {
    // the logging tag of the signer
    private static final String TAG = "ApproovMsgSign";

    private MockedStatic<Log> log;
    private CombinedSigningTest.TestSigner signer;

    private static void setLogLevel(int level) throws Exception {
        Field f = ApproovService.class.getDeclaredField("currentLogLevel");
        f.setAccessible(true);
        f.set(null, level);
    }

    @Before
    public void setUp() throws Exception {
        setLogLevel(1);
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting();
        signer = new CombinedSigningTest.TestSigner(ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
                .setUseInstallAndAccountMessageSigning());
        log = mockStatic(Log.class);
    }

    @After
    public void tearDown() throws Exception {
        log.close();
        setLogLevel(2);
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting();
    }

    private Request sign() throws Exception {
        return signer.handleInterceptorProcessedRequest(mock(ApproovService.class),
                CombinedSigningTest.tokenRequest(), CombinedSigningTest.tokenChanges());
    }

    private void verifyLogged(int warnings, int debugs, String text) {
        log.verify(() -> Log.w(eq(TAG), contains(text)), times(warnings));
        log.verify(() -> Log.d(eq(TAG), contains(text)), times(debugs));
    }

    @Test
    public void aMissingInstallSignatureIsWarnedOnceThenDebug() throws Exception {
        signer.installSignature = "";
        Request signed = sign();
        assertTrue(signed.header("Signature"), signed.header("Signature").startsWith("account=:"));
        verifyLogged(1, 0, "install signature");
        sign();
        verifyLogged(1, 1, "install signature");
        log.verify(() -> Log.e(eq(TAG), contains("unsigned")), never());
    }

    @Test
    public void aMissingAccountSignatureIsWarnedOnceThenDebug() throws Exception {
        signer.accountSignature = "";
        Request signed = sign();
        assertTrue(signed.header("Signature"), signed.header("Signature").startsWith("install=:"));
        verifyLogged(1, 0, "account signature");
        sign();
        verifyLogged(1, 1, "account signature");
    }

    @Test
    public void whenBothAreMissingTheRequestIsUnsignedAndLoggedAsAnErrorOnceThenDebug() throws Exception {
        signer.installSignature = "";
        signer.accountSignature = "";
        Request unsigned = sign();
        assertNull(unsigned.header("Signature"));
        assertNotNull(unsigned.header("Approov-Token"));
        log.verify(() -> Log.e(eq(TAG), contains("sent unsigned")), times(1));
        sign();
        log.verify(() -> Log.e(eq(TAG), contains("sent unsigned")), times(1));
        log.verify(() -> Log.d(eq(TAG), contains("sent unsigned")), times(1));
    }

    @Test
    public void theResetRestoresTheFirstTimeLogs() throws Exception {
        signer.installSignature = "";
        sign();
        sign();
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting();
        sign();
        verifyLogged(2, 1, "install signature");
    }
}
