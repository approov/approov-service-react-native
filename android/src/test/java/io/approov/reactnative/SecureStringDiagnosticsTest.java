package io.approov.reactnative;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.when;

import android.util.Log;

import com.criticalblue.approovsdk.Approov;

import java.lang.reflect.Field;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * When a secure string fetch fails and the status is sent in place of the placeholder, the debug
 * line names the field, the status, and the ARC and rejection reasons of that fetch when the SDK
 * gives them. A value is never logged. Runs without the mini-SDK.
 */
public class SecureStringDiagnosticsTest {
    private static final String TAG = "ApproovService";
    private static final String URL = "https://api.example.com/data?key=query-key";

    private InterceptorFixture fixture;
    private MockedStatic<Log> log;

    private static void setLogLevel(int level) throws Exception {
        Field f = ApproovService.class.getDeclaredField("currentLogLevel");
        f.setAccessible(true);
        f.set(null, level);
    }

    @Before
    public void setUp() throws Exception {
        setLogLevel(ApproovService.LOG_DEBUG);
        fixture = new InterceptorFixture();
        fixture.addSubstitutionHeader("Api-Key", "Bearer ");
        fixture.addSubstitutionQueryParam("key");
        log = mockStatic(Log.class);
    }

    @After
    public void tearDown() throws Exception {
        log.close();
        fixture.close();
        setLogLevel(ApproovService.LOG_INFO);
    }

    // every secure string fetch returns the given status, ARC and rejection reasons
    private void secureStringResult(Approov.TokenFetchStatus status, String arc, String reasons) {
        Approov.TokenFetchResult result = InterceptorFixture.result(status, "", null, null, arc);
        when(result.getRejectionReasons()).thenReturn(reasons);
        fixture.sdk.when(() -> Approov.fetchSecureStringAndWait(anyString(), any())).thenReturn(result);
    }

    private void send() throws Exception {
        fixture.send(InterceptorFixture.get(URL, "Api-Key", "Bearer header-key"));
    }

    // checks one debug line for the field holds the status, the ARC and the reasons, and no value
    private void verifyDebugLine(String field) {
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.contains(field)
                && msg.contains("status sent in its place") && msg.contains("REJECTED")
                && msg.contains("ARC 12345") && msg.contains("rejection reasons rooted,hooked")
                && !msg.contains("header-key") && !msg.contains("query-key"))));
    }

    @Test
    public void headerFailureLogsTheArcAndTheRejectionReasons() throws Exception {
        secureStringResult(Approov.TokenFetchStatus.REJECTED, "12345", "rooted,hooked");
        send();
        verifyDebugLine("header Api-Key");
    }

    @Test
    public void queryParameterFailureLogsTheArcAndTheRejectionReasons() throws Exception {
        secureStringResult(Approov.TokenFetchStatus.REJECTED, "12345", "rooted,hooked");
        send();
        verifyDebugLine("parameter key");
    }

    @Test
    public void noArcOrReasonsAddsNothing() throws Exception {
        secureStringResult(Approov.TokenFetchStatus.NO_NETWORK, "", null);
        send();
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.contains("ARC")
                || msg.contains("rejection reasons"))), never());
    }
}
