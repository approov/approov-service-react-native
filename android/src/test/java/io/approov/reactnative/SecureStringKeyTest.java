package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;

import android.util.Log;

import com.criticalblue.approovsdk.Approov;

import java.lang.reflect.Field;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * The package does not check a substitution value: every placeholder value goes to the SDK. If
 * the SDK refuses the value as a key (it throws), the value is sent exactly as the app wrote it,
 * under both standard mutators, and one debug line names the header or query parameter and the
 * exception type, never the value. A valid key is still substituted. Runs without the mini-SDK.
 */
public class SecureStringKeyTest {
    private static final String TAG = "ApproovService";
    private static final String LONG_VALUE = new String(new char[65]).replace('\0', 'k');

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
        fixture.addSubstitutionHeader("Authorization", "Bearer ");
        fixture.addSubstitutionQueryParam("key");
        log = mockStatic(Log.class);
    }

    @After
    public void tearDown() throws Exception {
        log.close();
        fixture.close();
        setLogLevel(ApproovService.LOG_INFO);
    }

    // the SDK refuses every key, as it does for an empty key or one over 64 characters
    private void sdkRefusesKeys() {
        fixture.sdk.when(() -> Approov.fetchSecureStringAndWait(anyString(), any()))
                .thenThrow(new IllegalArgumentException("refused"));
    }

    @Test
    public void aValueTheSdkRefusesIsLeftAsWrittenUnderBothStandardMutators() throws Exception {
        sdkRefusesKeys();
        for (ApproovServiceMutator mutator : new ApproovServiceMutator[] { ApproovServiceMutator.DEFAULT,
                ApproovServiceMutator.ALWAYS_PROCEED }) {
            ApproovService.setServiceMutator(mutator);
            Request request = InterceptorFixture.get("https://api.example.com/data?key=" + LONG_VALUE,
                    "Authorization", "Bearer " + LONG_VALUE);
            Request sent = fixture.send(request);
            assertEquals(request.header("Authorization"), sent.header("Authorization"));
            assertEquals(request.url().toString(), sent.url().toString());
        }
    }

    @Test
    public void aValueTheSdkRefusesLogsTheNameAndNotTheValue() throws Exception {
        sdkRefusesKeys();
        fixture.send(InterceptorFixture.get("https://api.example.com/data?key=" + LONG_VALUE, "Authorization",
                "Bearer " + LONG_VALUE));
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.equals(
                "secure string not substituted in header Authorization: key refused by the SDK "
                        + "(java.lang.IllegalArgumentException), placeholder left"))));
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.equals(
                "secure string not substituted in query parameter key: key refused by the SDK "
                        + "(java.lang.IllegalArgumentException), placeholder left"))));
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.contains("refused by the SDK")
                && (msg.contains(LONG_VALUE) || msg.contains("refused)")))), never());
    }

    @Test
    public void everyValueGoesToTheSdk() throws Exception {
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
        for (String value : new String[] { LONG_VALUE, "api:prod", "pay/key" }) {
            Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/data", "Authorization",
                    "Bearer " + value));
            fixture.sdk.verify(() -> Approov.fetchSecureStringAndWait(eq(value), any()));
            assertEquals("Bearer live-secret", sent.header("Authorization"));
        }
    }

    @Test
    public void anEmptyValueIsNotAPlaceholder() throws Exception {
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/data?key=", "Authorization",
                "Bearer "));
        assertEquals("Bearer", sent.header("Authorization"));
        fixture.sdk.verify(() -> Approov.fetchSecureStringAndWait(anyString(), any()), never());
    }
}
