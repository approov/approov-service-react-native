package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.never;

import com.criticalblue.approovsdk.Approov;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * A secure string is substituted only if the network stack carries it unchanged, every occurrence
 * of a substitution query parameter is substituted on its own, and the key is matched as a literal
 * string (spec 1.4). Runs without the mini-SDK.
 */
public class SubstitutionValueTest {
    private InterceptorFixture fixture;

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    // the secure string fetch for the key returns SUCCESS with the value
    private void secureString(String key, String value) {
        Approov.TokenFetchResult result = InterceptorFixture.result(Approov.TokenFetchStatus.SUCCESS, "", value,
                null, "");
        fixture.sdk.when(() -> Approov.fetchSecureStringAndWait(eq(key), any())).thenReturn(result);
    }

    @Test
    public void aHeaderValueOkHttpCannotCarryLeavesThePlaceholder() throws Exception {
        fixture.addSubstitutionHeader("Api-Key", "Bearer ");
        for (String value : new String[] { "café-secret", "del\u007fsecret", "line\nbreak" }) {
            secureString("header-key", value);
            Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x", "Api-Key",
                    "Bearer header-key"));
            assertEquals("Bearer header-key", sent.header("Api-Key"));
        }
        secureString("header-key", "tab\tsecret");
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x", "Api-Key",
                "Bearer header-key"));
        assertEquals("Bearer tab\tsecret", sent.header("Api-Key"));
    }

    @Test
    public void aHeaderValueWhoseEndsWouldBeTrimmedLeavesThePlaceholder() throws Exception {
        fixture.addSubstitutionHeader("Api-Key", "Bearer ");
        fixture.addSubstitutionHeader("Other-Key", "");
        for (String value : new String[] { "trail ", "trail\t" }) {
            secureString("header-key", value);
            Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x", "Api-Key",
                    "Bearer header-key"));
            assertEquals(value, "Bearer header-key", sent.header("Api-Key"));
        }
        // a space after the prefix is inside the value, which a header carries unchanged
        secureString("header-key", " lead");
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x", "Api-Key",
                "Bearer header-key"));
        assertEquals("Bearer  lead", sent.header("Api-Key"));
        // with no prefix it is at the start of the value
        sent = fixture.send(InterceptorFixture.get("https://api.example.com/x", "Other-Key", "header-key"));
        assertEquals("header-key", sent.header("Other-Key"));
    }

    @Test
    public void everyOccurrenceOfAQueryParameterIsSubstituted() throws Exception {
        fixture.addSubstitutionQueryParam("key");
        secureString("k1", "s1");
        secureString("k2", "s2");
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x?key=k1&x=1&key=k2", null,
                null));
        assertEquals("key=s1&x=1&key=s2", sent.url().encodedQuery());
    }

    @Test
    public void everyOccurrenceGetsTheStatusOfItsFailedFetch() throws Exception {
        fixture.addSubstitutionQueryParam("key");
        fixture.secureStringStatus(Approov.TokenFetchStatus.REJECTED);
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x?key=a&key=b", null, null));
        assertEquals("key=REJECTED&key=REJECTED", sent.url().encodedQuery());
    }

    @Test
    public void theKeyIsMatchedAsALiteralString() throws Exception {
        assertFalse(ApproovService.substitutionQueryPattern("api.key").matcher("?apiXkey=v").find());
        fixture.addSubstitutionQueryParam("api.key");
        secureString("k1", "wrong");
        secureString("k2", "right");
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x?apiXkey=k1&api.key=k2", null,
                null));
        assertEquals("apiXkey=k1&api.key=right", sent.url().encodedQuery());
    }

    @Test
    public void aQueryValueThatChangesTheUrlLeavesThePlaceholder() throws Exception {
        fixture.addSubstitutionQueryParam("key");
        for (String value : new String[] { "a&admin=1", "a#b", "line\nbreak" }) {
            secureString("k1", value);
            Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x?key=k1&x=1", null, null));
            assertEquals(value, "key=k1&x=1", sent.url().encodedQuery());
            assertNull(value, sent.url().queryParameter("admin"));
        }
    }

    @Test
    public void aQueryValueOkHttpPercentEncodesIsSubstituted() throws Exception {
        fixture.addSubstitutionQueryParam("key");
        secureString("k1", "a b");
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x?key=k1", null, null));
        assertEquals("a b", sent.url().queryParameter("key"));
    }

    @Test
    public void theFragmentIsNotSearched() throws Exception {
        fixture.addSubstitutionQueryParam("key");
        Approov.TokenFetchResult result = InterceptorFixture.result(Approov.TokenFetchStatus.SUCCESS, "", "s1",
                null, "");
        fixture.sdk.when(() -> Approov.fetchSecureStringAndWait(anyString(), any())).thenReturn(result);
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x?key=k1#key=k2", null, null));
        assertEquals("key=s1", sent.url().encodedQuery());
        assertEquals("key=k2", sent.url().encodedFragment());
    }

    @Test
    public void aQuestionMarkInTheFragmentStartsNoQuery() throws Exception {
        fixture.addSubstitutionQueryParam("key");
        fixture.secureStringStatus(Approov.TokenFetchStatus.REJECTED);
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/x#frag?key=k1", null, null));
        assertNull(sent.url().encodedQuery());
        assertEquals("frag?key=k1", sent.url().encodedFragment());
        fixture.sdk.verify(() -> Approov.fetchSecureStringAndWait(anyString(), any()), never());
    }
}
