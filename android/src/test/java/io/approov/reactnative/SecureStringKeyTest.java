package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;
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
 * A substitution value that cannot be a secure string key (empty, longer than 64 bytes, or holding
 * a character other than A-Z a-z 0-9 . _ ~ -) is not looked up and is sent exactly as the app
 * wrote it, under both standard mutators. One debug line names the header or query parameter, never
 * the value. A valid key is still substituted. Runs without the mini-SDK.
 */
public class SecureStringKeyTest {
    private static final String TAG = "ApproovService";
    private static final String LONG_KEY = new String(new char[65]).replace('\0', 'k');
    private static final String NOT_A_KEY = "not a key+/=";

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
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
        log = mockStatic(Log.class);
    }

    @After
    public void tearDown() throws Exception {
        log.close();
        fixture.close();
        setLogLevel(ApproovService.LOG_INFO);
    }

    // sends a header and a query value that are not keys and checks both go out unchanged, unfetched
    private void assertLeftAsWritten(String headerValue, String queryValue) throws Exception {
        Request request = InterceptorFixture.get("https://api.example.com/data?key=" + queryValue, "Authorization",
                "Bearer " + headerValue);
        Request sent = fixture.send(request);
        assertEquals(request.header("Authorization"), sent.header("Authorization"));
        assertEquals(request.url().toString(), sent.url().toString());
        fixture.sdk.verify(() -> Approov.fetchSecureStringAndWait(anyString(), any()), never());
    }

    @Test
    public void valuesThatAreNotKeysAreLeftAsWrittenUnderBothStandardMutators() throws Exception {
        for (ApproovServiceMutator mutator : new ApproovServiceMutator[] { ApproovServiceMutator.DEFAULT,
                ApproovServiceMutator.ALWAYS_PROCEED }) {
            ApproovService.setServiceMutator(mutator);
            assertLeftAsWritten(LONG_KEY, LONG_KEY);
            assertLeftAsWritten("eyJhbGci.eyJzdWIi.c2ln=", "a%20b");
        }
    }

    @Test
    public void aValueThatIsNotAKeyLogsTheNameAndNotTheValue() throws Exception {
        assertLeftAsWritten(NOT_A_KEY.replace(" ", "_"), LONG_KEY);
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.equals(
                "secure string not substituted in query parameter key: value is not a secure string key, "
                        + "placeholder left"))));
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.equals(
                "secure string not substituted in header Authorization: value is not a secure string key, "
                        + "placeholder left"))));
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.contains("not a secure string key")
                && msg.contains(LONG_KEY))), never());
    }

    @Test
    public void anEmptyValueIsLeftAsWritten() throws Exception {
        Request request = InterceptorFixture.get("https://api.example.com/data?key=", "Authorization", "Bearer ");
        Request sent = fixture.send(request);
        assertEquals("Bearer", sent.header("Authorization"));
        assertEquals(request.url().toString(), sent.url().toString());
        fixture.sdk.verify(() -> Approov.fetchSecureStringAndWait(anyString(), any()), never());
    }

    @Test
    public void aValidKeyIsStillSubstituted() throws Exception {
        String key = "Az09._~-" + new String(new char[56]).replace('\0', 'k');
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/data?key=" + key,
                "Authorization", "Bearer " + key));
        assertEquals("Bearer live-secret", sent.header("Authorization"));
        assertEquals("live-secret", sent.url().queryParameter("key"));
    }

    @Test
    public void theKeyRuleMatchesTheSdk() {
        assertTrue(ApproovInterceptor.isSecureStringKey("Az09._~-"));
        assertTrue(ApproovInterceptor.isSecureStringKey(new String(new char[64]).replace('\0', 'k')));
        assertFalse(ApproovInterceptor.isSecureStringKey(""));
        assertFalse(ApproovInterceptor.isSecureStringKey(LONG_KEY));
        assertFalse(ApproovInterceptor.isSecureStringKey("a b"));
        assertFalse(ApproovInterceptor.isSecureStringKey("a%20b"));
        assertFalse(ApproovInterceptor.isSecureStringKey("kéy"));
    }
}
