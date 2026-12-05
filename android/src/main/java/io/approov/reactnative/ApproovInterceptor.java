/*
 * MIT License
 *
 * Copyright (c) 2016-present, CriticalBlue Ltd.
 * 
 * Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
 * associated documentation files (the "Software"), to deal in the Software without restriction,
 * including without limitation the rights to use, copy, modify, merge, publish, distribute,
 * sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 * 
 * The above copyright notice and this permission notice shall be included in all copies or
 * substantial portions of the Software.
 * 
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
 * NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
 * NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
 * DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT
 * OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
 */

package io.approov.reactnative;

import java.io.IOException;
import java.lang.ref.WeakReference;
import java.util.regex.Pattern;
import java.util.regex.Matcher;
import java.util.Map;
import java.util.List;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

import okhttp3.HttpUrl;
import okhttp3.Interceptor;
import okhttp3.Request;
import okhttp3.Response;

import com.criticalblue.approovsdk.Approov;

// interceptor to add Approov tokens or substitute headers and query parameters
public class ApproovInterceptor implements Interceptor {
    // logging tag
    private final static String TAG = "ApproovService";

    // loopback and emulator aliases for the development machine, forwarded untouched only in
    // debuggable apps: 10.0.2.2 is the Android emulator, 10.0.3.2 is Genymotion
    static final Set<String> DEBUG_DEVELOPMENT_HOSTS = Collections.unmodifiableSet(
            new HashSet<>(Arrays.asList("127.0.0.1", "::1", "10.0.2.2", "10.0.3.2")));

    // The service this interceptor works for, held weakly: a client built before a React Native
    // reload (for example a cached or image-loading client) must not keep the old service and
    // its ReactContext alive.
    private volatile WeakReference<ApproovService> serviceRef;

    /**
     * Creates a new ApproovInterceptor for adding Approov protection to requests.
     *
     * @param approovService the Approov service being used
     */
    public ApproovInterceptor(ApproovService approovService) {
        this.serviceRef = new WeakReference<>(approovService);
    }

    /**
     * Returns the service to use for a request: the one this interceptor was created for, or the
     * newest service once that one has been replaced by a React Native reload. A client built
     * before the reload then uses the configuration and pins of the live service.
     *
     * @return the service, or null if there is none
     */
    ApproovService service() {
        ApproovService service = serviceRef.get();
        if ((service == null) || service.isSuperseded()) {
            ApproovService latest = ApproovService.latest();
            if (latest != null) {
                serviceRef = new WeakReference<>(latest);
                service = latest;
            }
        }
        return service;
    }

    /**
     * Returns a diagnostic string describing the state of a header value.
     * Matches the iOS headerStateForValue: format.
     *
     * @param value the header value (may be null)
     * @return "missing", "empty", or "present(len=N)"
     */
    private static String headerState(String value) {
        if (value == null) return "missing";
        if (value.isEmpty()) return "empty";
        return "present(len=" + value.length() + ")";
    }

    @Override
    public Response intercept(Chain chain) throws IOException {
        Request request = chain.request();

        // WebSockets are not supported. OkHttp runs application interceptors on the upgrade
        // request (it sets "Upgrade: websocket" before the call starts) but skips network
        // interceptors, so ApproovPinningInterceptor never checks the connection. Forward the
        // upgrade untouched: no token, no secure string substitution and no signature, so
        // nothing Approov issues travels over a connection Approov has not pinned.
        if ("websocket".equalsIgnoreCase(request.header("Upgrade"))) {
            ApproovService.log(ApproovService.LOG_DEBUG, TAG,
                    "WebSocket upgrade forwarded without Approov processing (not supported): " + request.url());
            return chain.proceed(request);
        }

        // the mutator in force now governs every attempt of the request, so it is tagged on the
        // request; a request this interceptor already processed, such as one an app interceptor
        // sends again from its response, keeps the mutator it was first processed with
        ApproovServiceMutator mutator = ApproovService.mutatorFor(request);

        // proceed with the rest of the chain; OkHttp rethrows an unchecked exception from an
        // interceptor on its dispatcher thread, which ends the app, so one from the SDK or from
        // building the request fails only this request. Only the class is named, as OkHttp quotes
        // a header value it refuses.
        Request protectedRequest;
        try {
            protectedRequest = protect(request, mutator);
        } catch (RuntimeException e) {
            String message = "Approov processing failed: " + e.getClass().getName();
            ApproovService.log(ApproovService.LOG_ERROR, TAG, message);
            throw new ApproovException(message, e);
        }
        if (protectedRequest.tag(ApproovServiceMutator.class) != mutator)
            protectedRequest = protectedRequest.newBuilder().tag(ApproovServiceMutator.class, mutator).build();
        return chain.proceed(protectedRequest);
    }

    /**
     * Applies Approov processing to a request and records which headers it added or changed, so
     * that ApproovPinningInterceptor can remove them from a redirect to another origin (scheme,
     * host or port). A request built from one Approov already processed for another origin (such
     * as a new call from Response.request()) first has those credentials removed.
     *
     * @param original the request as the app presents it
     * @param mutator the service mutator for the request
     * @return the request to send
     * @throws IOException if processing must fail the request
     */
    private Request protect(Request original, ApproovServiceMutator mutator) throws IOException {
        ApproovIssuedHeaders earlier = original.tag(ApproovIssuedHeaders.class);
        if (earlier != null)
            original = earlier.stripIfOtherOrigin(original);
        return ApproovIssuedHeaders.tag(original, process(original, mutator));
    }

    // Adds the Approov token, trace ID, secure string substitutions and any signature to a
    // request, or returns it unchanged if it must not be protected.
    private Request process(Request request, ApproovServiceMutator mutator) throws IOException {
        ApproovService approovService = service();
        if (approovService == null)
            return request;

        // if there are any accesses to localhost then they are just passed through
        String url = request.url().toString();
        String host = request.url().host();

        if (host.equals("localhost")) {
            if (!approovService.isSuppressLoggingUnknownURL())
                ApproovService.log(ApproovService.LOG_DEBUG, TAG, "localhost forwarded: " + url);
            return request;
        }

        // In a debug build, also forward the other addresses used to reach the development
        // machine, such as Metro on the emulator at 10.0.2.2. They are never Approov-protected
        // and, being cleartext, would otherwise cost a token fetch that returns BAD_URL.
        if (DEBUG_DEVELOPMENT_HOSTS.contains(host) && approovService.isAppDebuggable()) {
            if (!approovService.isSuppressLoggingUnknownURL())
                ApproovService.log(ApproovService.LOG_DEBUG, TAG, "development host forwarded: " + url);
            return request;
        }

        // check if we should intercept this request
        try {
            Request appRequest = request;
            if (!ApproovService.callMutator("handleInterceptorShouldProcessRequest",
                    () -> mutator.handleInterceptorShouldProcessRequest(approovService, appRequest), false))
                return request;
        } catch (ApproovException e) {
            throw new IOException(e);
        }

        // Protected request paths MUST await initialize(). There is no startup grace period.
        if (!approovService.isInitialized()) {
            approovService.logUninitializedForward(TAG, url);
            return request;
        }

        if (!approovService.isApproovEnabled()) {
            approovService.logBypassForward(TAG, url);
            return request;
        }

        // update the data hash based on any token binding header (presence is optional)
        String bindingHeader = approovService.getBindingHeader();
        if ((bindingHeader != null) && !bindingHeader.equals("") && request.headers().names().contains(bindingHeader)) {
            Approov.setDataHashInToken(request.header(bindingHeader));
            ApproovService.log(ApproovService.LOG_DEBUG, TAG, "setting data hash for binding header " + bindingHeader);
        }

        // request an Approov token for the domain and log unless suppressed
        Approov.TokenFetchResult approovResults = approovService.fetchApproovTokenAndWait(url);
        ApproovService.recordLastARC(approovResults);
        if (!approovService.isSuppressLoggingUnknownURL()
                || (approovResults.getStatus() != Approov.TokenFetchStatus.UNKNOWN_URL))
            ApproovService.log(ApproovService.LOG_DEBUG, TAG, "token for " + loggableUrl(request.url()) + ": "
                    + approovResults.getLoggableToken());

        // Acknowledge configuration changes before reading the latest pins. Refresh only once
        // if both flags are set. The shared network interceptor will check this same request
        // against the new pins, so no client rebuild or forced retry is needed.
        boolean configChanged = approovResults.isConfigChanged();
        if (configChanged) {
            ApproovService.log(ApproovService.LOG_DEBUG, TAG, "dynamic config update received");
            Approov.fetchConfig();
        }
        if (configChanged || approovResults.isForceApplyPins()) {
            ApproovService.log(ApproovService.LOG_DEBUG, TAG, "refreshing shared pins before network verification");
            try {
                approovService.rebuildPins();
            } catch (RuntimeException e) {
                // OkHttp rethrows an unchecked exception from an interceptor on its dispatcher
                // thread, which ends the app. Fail only this request.
                throw new ApproovException("Approov pins could not be refreshed", e);
            }
        }

        // secure strings are only substituted on a token-protected (SUCCESS) or secrets-only
        // (UNPROTECTED_URL) API over TLS, whatever the mutator decides
        String undelivered = undeliveredReason(request.url(), approovResults.getStatus());
        boolean undeliveredWarns = isConfigurationReason(request.url(), approovResults.getStatus());

        // a failure status says nothing about the host, so a host that is not an Approov API domain
        // is treated like UNKNOWN_URL and the request is sent untouched; the mutator is still called
        // so that an app's own mutator may abort it, while the standard decisions never do
        Approov.TokenFetchStatus tokenStatus = approovResults.getStatus();
        boolean failure = (tokenStatus != Approov.TokenFetchStatus.SUCCESS)
                && (tokenStatus != Approov.TokenFetchStatus.UNPROTECTED_URL)
                && (tokenStatus != Approov.TokenFetchStatus.UNKNOWN_URL);
        if (failure && !ApproovService.isApproovApiHost(host)) {
            Approov.TokenFetchResult tokenResults = approovResults;
            try {
                Boolean decision = ApproovService.callMutator("handleInterceptorFetchTokenResult",
                        () -> mutator.handleInterceptorFetchTokenResult(approovService, tokenResults, url), true);
                if (decision == null)
                    ApproovService.log(ApproovService.LOG_DEBUG, TAG, "token fetch abort ignored for " + host
                            + ", not an Approov API domain");
            } catch (ApproovException e) {
                throw new IOException(e);
            }
            ApproovService.log(ApproovService.LOG_DEBUG, TAG, "token fetch for " + host + ": " + tokenStatus
                    + ", not an Approov API domain, forwarded untouched");
            logUndeliveredPlaceholders(approovService, request, undelivered, undeliveredWarns);
            return request;
        }

        // check if the request should proceed based on the token fetch result; a secrets-only API
        // (UNPROTECTED_URL, a domain added with -noApproovToken) gets its secure strings but no
        // Approov headers, whatever the mutator decides
        boolean secretsOnly = (tokenStatus == Approov.TokenFetchStatus.UNPROTECTED_URL);
        boolean proceedWithHeaders;
        try {
            Approov.TokenFetchResult tokenResults = approovResults;
            proceedWithHeaders = ApproovService.callMutator("handleInterceptorFetchTokenResult",
                    () -> mutator.handleInterceptorFetchTokenResult(approovService, tokenResults, url), false);
        } catch (ApproovException e) {
            throw new IOException(e);
        }
        if (tokenStatus == Approov.TokenFetchStatus.UNKNOWN_URL) {
            // a host not added to Approov has nothing added or substituted, whatever the mutator decided
            logUndeliveredPlaceholders(approovService, request, undelivered, undeliveredWarns);
            return request;
        }
        if (failure && !proceedWithHeaders) {
            // the mutator decided to send the request untouched on a failure status, so it also
            // carries no secure strings
            ApproovService.log(ApproovService.LOG_DEBUG, TAG, "token fetch for " + host + ": " + tokenStatus
                    + ", proceeding with no Approov header");
            logUndeliveredPlaceholders(approovService, request, undelivered, undeliveredWarns);
            return request;
        }

        // a request that is not https, or whose token fetch status is BAD_URL, goes out exactly as the
        // app wrote it, with no token header, trace header, secure string or signature. A failure
        // status on an https request keeps its token header below.
        boolean https = request.isHttps();
        if ((tokenStatus == Approov.TokenFetchStatus.BAD_URL) || !https) {
            ApproovService.log(ApproovService.LOG_DEBUG, TAG, "token fetch for " + host + ": " + tokenStatus
                    + ", " + (https ? "bad URL" : "request is not https") + ", proceeding with no Approov header");
            logUndeliveredPlaceholders(approovService, request, undelivered, undeliveredWarns);
            return request;
        }

        // capture pre-mutation header state for diagnostics
        String tokenHeaderKey = approovService.getTokenHeader();
        String tokenBefore = request.header(tokenHeaderKey);

        // add the token and trace headers on any https request the mutator lets proceed with them,
        // where after a failed fetch the token header holds an empty token or the status, and none on
        // a secrets-only request or a SUCCESS the mutator declined
        String addedTokenHeader = null;
        String addedTraceIDHeader = null;
        String traceIDHeader = approovService.getTraceIDHeader();
        if (proceedWithHeaders && !secretsOnly) {
            if (failure)
                ApproovService.log(ApproovService.LOG_DEBUG, TAG, "token fetch for " + host + ": " + tokenStatus
                        + (approovService.getUseApproovStatusIfNoToken()
                        ? ", proceeding with the status in the token header"
                        : ", proceeding with an empty token header"));
            addedTokenHeader = tokenHeaderKey;
            request = request.newBuilder()
                    .header(addedTokenHeader, buildTokenHeaderValue(approovService, approovResults))
                    .build();

            // the trace header is sent whenever the SDK provides a value, even an empty one, so
            // that the backend has evidence that Approov processing occurred
            String traceID = approovResults.getTraceID();
            if ((traceIDHeader != null) && (traceID != null)) {
                addedTraceIDHeader = traceIDHeader;
                request = request.newBuilder().header(traceIDHeader, traceID).build();
            }
        }

        // log the request mutation result (matches the iOS "task mutation" line); per-request
        // detail is DEBUG on both platforms
        String tokenAfter = request.header(tokenHeaderKey);
        String traceAfter = (traceIDHeader != null) ? request.header(traceIDHeader) : null;
        ApproovService.log(ApproovService.LOG_DEBUG, TAG, "request mutation " + url
                + " token=" + headerState(tokenBefore) + "->" + headerState(tokenAfter)
                + " trace=" + headerState(traceAfter));

        // we now deal with any header substitutions
        Map<String, String> subsHeaders = approovService.getSubstitutionHeaders();
        List<String> substitutedHeaders = new ArrayList<>();
        for (Map.Entry<String, String> entry : subsHeaders.entrySet()) {
            String header = entry.getKey();
            String prefix = entry.getValue();
            String value = request.header(header);
            if ((value != null) && value.startsWith(prefix) && (value.length() > prefix.length())) {
                // the placeholder is left if the request may not receive secure strings
                if (undelivered != null) {
                    logPlaceholderLeft(undeliveredWarns, "secure string not substituted in header " + header
                            + ": " + undelivered + ", placeholder left");
                    continue;
                }
                // a value that cannot be a secure string key is not looked up and stays as written
                if (!isSecureStringKey(value.substring(prefix.length()))) {
                    ApproovService.log(ApproovService.LOG_DEBUG, TAG, "secure string not substituted in header "
                            + header + ": value is not a secure string key, placeholder left");
                    continue;
                }
                approovResults = Approov.fetchSecureStringAndWait(value.substring(prefix.length()), null);
                ApproovService.recordLastARC(approovResults);
                ApproovService.log(ApproovService.LOG_DEBUG, TAG, "substituting header: " + header + ", " + approovResults.getStatus().toString());

                // check if the substitution should proceed; the request continues unless the mutator
                // throws, and a decision to substitute with no secure string is treated like a
                // decision not to substitute
                boolean substitute;
                try {
                    Approov.TokenFetchResult headerResults = approovResults;
                    substitute = ApproovService.callMutator("handleInterceptorHeaderSubstitutionResult",
                            () -> mutator.handleInterceptorHeaderSubstitutionResult(approovService, headerResults,
                                    header), false);
                } catch (ApproovException e) {
                    throw new IOException(e);
                }
                String secureString = secureStringValue(substitute, approovResults);
                String failureStatus = failureStatusValue(approovResults);
                if (secureString != null) {
                    if (!ApproovService.isCarriedInHeader(prefix + secureString)) {
                        // a value a header cannot carry leaves the placeholder and is never logged
                        ApproovService.log(ApproovService.LOG_WARN, TAG, "secure string not substituted in header "
                                + header + ": invalid character in value, placeholder left");
                    } else {
                        // substitute the header
                        request = request.newBuilder().header(header, prefix + secureString).build();
                        substitutedHeaders.add(header);
                    }
                } else if (failureStatus != null) {
                    // the failure status replaces the placeholder, after any required prefix
                    ApproovService.log(ApproovService.LOG_DEBUG, TAG, "secure string not substituted in header "
                            + header + ": secure string fetch status " + failureStatus
                            + fetchDiagnostics(approovResults) + ", status sent in its place");
                    request = request.newBuilder().header(header, prefix + failureStatus).build();
                } else {
                    ApproovService.log(ApproovService.LOG_DEBUG, TAG, "secure string not substituted in header "
                            + header + ": secure string fetch status " + approovResults.getStatus()
                            + ", placeholder left");
                }
            }
        }

        // we now deal with any query parameter substitutions; every occurrence of a parameter in the
        // query is substituted, each value looked up as its own key, and the search is confined to the
        // query after the first '?' and before any '#'
        String originalURL = request.url().toString();
        String currentURL = originalURL;
        List<String> substitutedQueryParams = new ArrayList<>();
        Map<String, Pattern> queryParams = approovService.getSubstitutionQueryParams();
        for (Map.Entry<String, Pattern> entry : queryParams.entrySet()) {
            String queryKey = entry.getKey();
            Pattern pattern = entry.getValue();
            int occurrence = 0;
            // a '?' after the first '#' is in the fragment, so the URL has no query
            int queryAt = currentURL.indexOf('?');
            int fragmentAt = currentURL.indexOf('#');
            int from = ((fragmentAt >= 0) && (queryAt > fragmentAt)) ? -1 : queryAt;
            while (from >= 0) {
                int hash = currentURL.indexOf('#', from);
                Matcher matcher = pattern.matcher(currentURL);
                matcher.region(from, (hash < 0) ? currentURL.length() : hash);
                if (!matcher.find())
                    break;
                // the placeholder is left if the request may not receive secure strings
                if (undelivered != null) {
                    logPlaceholderLeft(undeliveredWarns, "secure string not substituted in query parameter "
                            + queryKey + ": " + undelivered + ", placeholder left");
                    break;
                }

                // we have found an occurrence of the query parameter to be replaced so we look up its
                // value as a key for a secure string
                int start = matcher.start(1);
                from = matcher.end(1);
                String queryValue = matcher.group(1);
                // a value that cannot be a secure string key is not looked up and stays as written
                if (!isSecureStringKey(queryValue)) {
                    ApproovService.log(ApproovService.LOG_DEBUG, TAG, "secure string not substituted in query "
                            + "parameter " + queryKey + ": value is not a secure string key, placeholder left");
                    continue;
                }
                approovResults = Approov.fetchSecureStringAndWait(queryValue, null);
                ApproovService.recordLastARC(approovResults);
                ApproovService.log(ApproovService.LOG_DEBUG, TAG, "substituting query parameter: " + queryKey + ", " + approovResults.getStatus().toString());

                // check if the substitution should proceed; the request continues unless the mutator
                // throws, and a decision to substitute with no secure string is treated like a
                // decision not to substitute
                boolean substitute;
                try {
                    Approov.TokenFetchResult queryResults = approovResults;
                    substitute = ApproovService.callMutator("handleInterceptorQueryParamSubstitutionResult",
                            () -> mutator.handleInterceptorQueryParamSubstitutionResult(approovService,
                                    queryResults, queryKey), false);
                } catch (ApproovException e) {
                    throw new IOException(e);
                }
                String secureString = secureStringValue(substitute, approovResults);
                String failureStatus = failureStatusValue(approovResults);
                if (secureString != null) {
                    // substitute this occurrence and read it back from the URL as OkHttp stores it,
                    // leaving the placeholder if OkHttp would not carry the value unchanged; the
                    // value is never logged
                    String candidateURL = new StringBuilder(currentURL).replace(start, from, secureString)
                            .toString();
                    if (ApproovService.isCarriedInQuery(candidateURL, pattern, occurrence, secureString)) {
                        currentURL = candidateURL;
                        from = start + secureString.length();
                        if (!substitutedQueryParams.contains(queryKey))
                            substitutedQueryParams.add(queryKey);
                    } else {
                        ApproovService.log(ApproovService.LOG_WARN, TAG, "secure string not substituted in query "
                                + "parameter " + queryKey + ": value cannot be carried in the URL, placeholder left");
                    }
                } else if (failureStatus != null) {
                    // the failure status replaces this occurrence of the placeholder
                    ApproovService.log(ApproovService.LOG_DEBUG, TAG, "secure string not substituted in query "
                            + "parameter " + queryKey + ": secure string fetch status " + failureStatus
                            + fetchDiagnostics(approovResults) + ", status sent in its place");
                    currentURL = new StringBuilder(currentURL).replace(start, from, failureStatus).toString();
                    from = start + failureStatus.length();
                } else {
                    ApproovService.log(ApproovService.LOG_DEBUG, TAG, "secure string not substituted in query "
                            + "parameter " + queryKey + ": secure string fetch status " + approovResults.getStatus()
                            + ", placeholder left");
                }
                occurrence++;
            }
        }
        if (!currentURL.equals(originalURL))
            request = request.newBuilder().url(currentURL).build();

        // allow the mutator to perform any final modifications to the request,
        // including signing
        try {
            ApproovRequestMutations mutations = new ApproovRequestMutations();
            mutations.setTokenHeaderKey(addedTokenHeader);
            mutations.setTraceIDHeaderKey(addedTraceIDHeader);
            mutations.setSubstitutionHeaderKeys(substitutedHeaders);
            mutations.setSubstitutionQueryParamResults(currentURL, substitutedQueryParams);
            request = mutator.handleInterceptorProcessedRequest(approovService, request, mutations);
        } catch (ApproovException e) {
            throw new IOException(ApproovService.mutatorAbort("handleInterceptorProcessedRequest", e));
        } catch (IllegalStateException e) {
            // strict signing failures (unsupported algorithm, required body digest) must
            // fail closed as a clean network error rather than an unchecked crash
            throw new IOException(e);
        } catch (RuntimeException e) {
            throw ApproovService.mutatorFailure("handleInterceptorProcessedRequest", e);
        }

        return request;
    }

    /**
     * Gets a URL for the log, without its user info, query or fragment, which can hold secrets.
     *
     * @param url the URL
     * @return the URL without user info, query or fragment
     */
    static String loggableUrl(HttpUrl url) {
        return url.newBuilder().username("").password("").query(null).fragment(null).build().toString();
    }

    /**
     * Builds the value of the Approov token header from a token fetch result: the prefix and the
     * token, or the prefix and the status name if there is no token and the app set
     * setUseApproovStatusIfNoToken.
     *
     * @param approovService the service holding the token prefix and the option
     * @param approovResults the token fetch result
     * @return the value to set on the Approov token header
     */
    private static String buildTokenHeaderValue(ApproovService approovService,
            Approov.TokenFetchResult approovResults) {
        String token = approovResults.getToken();
        if ((token == null) || token.isEmpty()) {
            if (approovService.getUseApproovStatusIfNoToken())
                return approovService.getTokenPrefix() + approovResults.getStatus().name();
            return approovService.getTokenPrefix();
        }
        return approovService.getTokenPrefix() + token;
    }

    /**
     * Gets the secure string to substitute for a placeholder: the value of a SUCCESS fetch the
     * mutator decided to substitute. An empty or missing value is not substituted.
     *
     * @param substitute the decision of the substitution hook
     * @param approovResults the secure string fetch result
     * @return the secure string, or null if the placeholder is not substituted with one
     */
    private static String secureStringValue(boolean substitute, Approov.TokenFetchResult approovResults) {
        if (!substitute || (approovResults.getStatus() != Approov.TokenFetchStatus.SUCCESS))
            return null;
        String secureString = approovResults.getSecureString();
        return ((secureString == null) || secureString.isEmpty()) ? null : secureString;
    }

    /**
     * Gets the value written in place of a placeholder whose secure string fetch failed, which is
     * the status name, such as "REJECTED". SUCCESS has none, as it substitutes the secure string.
     * UNKNOWN_KEY has none either: the value is not a secure string key, so it is left as the app
     * wrote it.
     *
     * @param approovResults the secure string fetch result
     * @return the status to write in place of the placeholder, or null for SUCCESS and UNKNOWN_KEY
     */
    private static String failureStatusValue(Approov.TokenFetchResult approovResults) {
        Approov.TokenFetchStatus status = approovResults.getStatus();
        if ((status == Approov.TokenFetchStatus.SUCCESS) || (status == Approov.TokenFetchStatus.UNKNOWN_KEY))
            return null;
        return status.name();
    }

    /**
     * Determines if a substitution value can be a secure string key: 1 to 64 bytes, each one of
     * A-Z a-z 0-9 . _ ~ -. The SDK refuses any other key, so such a value is not looked up.
     *
     * @param value the value the app wrote in place of a secure string
     * @return true if the value can be a secure string key, false otherwise
     */
    static boolean isSecureStringKey(String value) {
        if ((value == null) || value.isEmpty() || (value.length() > 64))
            return false;
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            boolean allowed = ((c >= 'A') && (c <= 'Z')) || ((c >= 'a') && (c <= 'z')) || ((c >= '0') && (c <= '9'))
                    || (c == '.') || (c == '_') || (c == '~') || (c == '-');
            if (!allowed)
                return false;
        }
        return true;
    }

    /**
     * Gets the ARC and the rejection reasons of a fetch result for a log line, each one only if the
     * SDK gives it. Neither one is a secure string value.
     *
     * @param approovResults the fetch result
     * @return the text to add to the log line, or an empty string
     */
    private static String fetchDiagnostics(Approov.TokenFetchResult approovResults) {
        StringBuilder diagnostics = new StringBuilder();
        String arc = approovResults.getARC();
        if ((arc != null) && !arc.isEmpty())
            diagnostics.append(", ARC ").append(arc);
        String rejectionReasons = approovResults.getRejectionReasons();
        if ((rejectionReasons != null) && !rejectionReasons.isEmpty())
            diagnostics.append(", rejection reasons ").append(rejectionReasons);
        return diagnostics.toString();
    }

    /**
     * Determines why a request whose token fetch returned the given status receives no secure
     * strings, since they are only sent to a token-protected (SUCCESS) or secrets-only
     * (UNPROTECTED_URL) API over TLS.
     *
     * @param url the request URL
     * @param status the token fetch status
     * @return the reason, or null if secure strings may be substituted
     */
    static String undeliveredReason(HttpUrl url, Approov.TokenFetchStatus status) {
        if (!url.isHttps())
            return "request is not https";
        if ((status == Approov.TokenFetchStatus.SUCCESS) || (status == Approov.TokenFetchStatus.UNPROTECTED_URL))
            return null;
        return "token fetch status " + status;
    }

    /**
     * Determines if a placeholder left for a request is due to a configuration problem that is
     * worth a warning, as the request is not https or the SDK reports its URL as BAD_URL. Any
     * other placeholder left is logged at debug level only.
     *
     * @param url the request URL
     * @param status the token fetch status
     * @return true if the reason is a configuration problem, false otherwise
     */
    static boolean isConfigurationReason(HttpUrl url, Approov.TokenFetchStatus status) {
        return !url.isHttps() || (status == Approov.TokenFetchStatus.BAD_URL);
    }

    // logs a placeholder left in place, as a warning or at debug level; a value is never logged
    private static void logPlaceholderLeft(boolean warn, String message) {
        ApproovService.log(warn ? ApproovService.LOG_WARN : ApproovService.LOG_DEBUG, TAG, message);
    }

    /**
     * Logs by name each substitution header and query parameter a request carries that is left
     * unchanged because the request may not receive secure strings. A value is never logged.
     *
     * @param approovService the service holding the substitution configuration
     * @param request the request carrying any placeholders
     * @param reason why no secure string is delivered, or null if they are
     * @param warn true if the reason is a configuration problem
     */
    private static void logUndeliveredPlaceholders(ApproovService approovService, Request request, String reason,
            boolean warn) {
        if (reason == null)
            return;
        for (Map.Entry<String, String> entry : approovService.getSubstitutionHeaders().entrySet()) {
            String value = request.header(entry.getKey());
            String prefix = entry.getValue();
            if ((value != null) && value.startsWith(prefix) && (value.length() > prefix.length()))
                logPlaceholderLeft(warn, "secure string not substituted in header " + entry.getKey() + ": "
                        + reason + ", placeholder left");
        }
        String url = request.url().toString();
        for (Map.Entry<String, Pattern> entry : approovService.getSubstitutionQueryParams().entrySet()) {
            if (entry.getValue().matcher(url).find())
                logPlaceholderLeft(warn, "secure string not substituted in query parameter " + entry.getKey()
                        + ": " + reason + ", placeholder left");
        }
    }
}
