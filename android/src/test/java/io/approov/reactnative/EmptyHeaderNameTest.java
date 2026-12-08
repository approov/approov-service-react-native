package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.mockito.Mockito.CALLS_REAL_METHODS;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * A trace header name that is null or empty means no trace header: the request is sent with its token and no
 * trace header. A token header name that is null or empty is refused and the current one is kept, so a request
 * never goes out without its token. Runs without the mini-SDK.
 */
public class EmptyHeaderNameTest {
    private static final String URL = "https://api.example.com/data";

    private InterceptorFixture fixture;

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    @Test
    public void anEmptyOrNullTraceHeaderNameSendsNoTraceHeader() throws Exception {
        for (String name : new String[] { "", null }) {
            when(fixture.service.getTraceIDHeader()).thenReturn(name);
            Request sent = fixture.send(InterceptorFixture.get(URL, null, null));
            assertNotNull("trace header name " + name + ": the request must be sent", sent);
            assertEquals("trace header name " + name, "token", sent.header("Approov-Token"));
            assertNull("trace header name " + name, sent.header("Approov-TraceID"));
        }
    }

    @Test
    public void anEmptyOrNullTokenHeaderNameIsRefused() {
        ApproovService service = mock(ApproovService.class, CALLS_REAL_METHODS);
        service.setTokenHeader("X-Token", "Bearer ");
        service.setTokenHeader("", "Other ");
        assertEquals("X-Token", service.getTokenHeader());
        service.setTokenHeader(null, null);
        assertEquals("X-Token", service.getTokenHeader());
    }
}
