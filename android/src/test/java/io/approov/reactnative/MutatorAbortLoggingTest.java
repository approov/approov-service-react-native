package io.approov.reactnative;

import static org.junit.Assert.assertThrows;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;

import android.util.Log;

import com.criticalblue.approovsdk.Approov;

import java.io.IOException;
import java.lang.reflect.Field;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * An abort by an app's own service mutator is logged at error level and names the hook that
 * aborted the request. An abort by a standard decision is not logged this way. The message of the
 * exception is never logged, as it can quote a header value. Runs without the mini-SDK.
 */
public class MutatorAbortLoggingTest {
    private static final String TAG = "ApproovService";
    private static final String URL = "https://api.example.com/data?key=query-key";

    private InterceptorFixture fixture;
    private MockedStatic<Log> log;

    // an app's own exception, whose message must not be logged
    private static final class AppAbort extends ApproovException {
        AppAbort() {
            super("secret-value");
        }
    }

    private static void setLogLevel(int level) throws Exception {
        Field f = ApproovService.class.getDeclaredField("currentLogLevel");
        f.setAccessible(true);
        f.set(null, level);
    }

    @Before
    public void setUp() throws Exception {
        setLogLevel(ApproovService.LOG_DEBUG);
        fixture = new InterceptorFixture();
        fixture.addSubstitutionHeader("Api-Key", "");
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

    private Request appRequest() {
        return InterceptorFixture.get(URL, "Api-Key", "header-key");
    }

    // checks one error line names the hook and the exception class, and not the message
    private void verifyAbortLogged(String hook) {
        log.verify(() -> Log.e(eq(TAG), argThat((String msg) -> msg.contains("ApproovServiceMutator." + hook)
                && msg.contains("aborted the request") && msg.contains(AppAbort.class.getName())
                && !msg.contains("secret-value"))));
    }

    @Test
    public void anAbortOfTheFetchTokenHookIsLoggedWithTheHookName() throws Exception {
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorFetchTokenResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String url) throws ApproovException {
                throw new AppAbort();
            }
        });
        assertThrows(IOException.class, () -> fixture.send(appRequest()));
        verifyAbortLogged("handleInterceptorFetchTokenResult");
    }

    @Test
    public void anAbortOfTheHeaderSubstitutionHookIsLoggedWithTheHookName() throws Exception {
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorHeaderSubstitutionResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String header) throws ApproovException {
                throw new AppAbort();
            }
        });
        assertThrows(IOException.class, () -> fixture.send(appRequest()));
        verifyAbortLogged("handleInterceptorHeaderSubstitutionResult");
    }

    @Test
    public void anAbortOfTheQueryParameterSubstitutionHookIsLoggedWithTheHookName() throws Exception {
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorQueryParamSubstitutionResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String queryKey) throws ApproovException {
                throw new AppAbort();
            }
        });
        assertThrows(IOException.class, () -> fixture.send(InterceptorFixture.get(URL, null, null)));
        verifyAbortLogged("handleInterceptorQueryParamSubstitutionResult");
    }

    @Test
    public void anAbortOfTheProcessedRequestHookIsLoggedWithTheHookName() throws Exception {
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public Request handleInterceptorProcessedRequest(ApproovService service, Request request,
                    ApproovRequestMutations changes) throws ApproovException {
                throw new AppAbort();
            }
        });
        assertThrows(IOException.class, () -> fixture.send(appRequest()));
        verifyAbortLogged("handleInterceptorProcessedRequest");
    }

    @Test
    public void aStandardDecisionAbortIsNotLoggedAsAMutatorAbort() throws Exception {
        fixture.tokenStatus(Approov.TokenFetchStatus.REJECTED);
        assertThrows(IOException.class, () -> fixture.send(appRequest()));
        log.verify(() -> Log.e(eq(TAG), argThat((String msg) -> msg.contains("aborted the request"))), never());
    }
}
