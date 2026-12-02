package io.approov.reactnative;

import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;

import android.util.Log;

import java.lang.reflect.Field;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * The debug line with the loggable token gives the request URL without its user info, query or
 * fragment, which can hold secrets (spec 5.10). Runs without the mini-SDK.
 */
public class TokenLogTest {
    private static final String TAG = "ApproovService";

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
        log = mockStatic(Log.class);
    }

    @After
    public void tearDown() throws Exception {
        log.close();
        fixture.close();
        setLogLevel(ApproovService.LOG_INFO);
    }

    @Test
    public void theTokenLineHasNoUserInfoQueryOrFragment() throws Exception {
        fixture.send(InterceptorFixture.get("https://user:pw@api.example.com/data?key=query-key#frag", null, null));
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) ->
                msg.startsWith("token for https://api.example.com/data: "))));
        log.verify(() -> Log.d(eq(TAG), argThat((String msg) -> msg.startsWith("token for")
                && (msg.contains("query-key") || msg.contains("user") || msg.contains("frag")))), never());
    }
}
