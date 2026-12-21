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

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.util.Log;

import com.facebook.react.bridge.Promise;
import com.facebook.react.bridge.ReactApplicationContext;
import com.facebook.react.bridge.ReactContextBaseJavaModule;
import com.facebook.react.bridge.ReactMethod;
import com.facebook.react.bridge.JavaOnlyArray;
import com.facebook.react.bridge.JavaOnlyMap;
import com.facebook.react.bridge.WritableMap;
import com.facebook.react.bridge.ReadableMap;
import com.facebook.react.bridge.ReadableArray;
import com.facebook.react.bridge.ReadableType;
import com.facebook.react.bridge.WritableArray;
import com.facebook.react.bridge.Arguments;
import com.facebook.react.modules.network.NetworkingModule;
import com.facebook.react.modules.network.OkHttpClientProvider;
import com.facebook.react.modules.network.OkHttpClientFactory;
import com.facebook.react.modules.network.CookieJarContainer;
import com.facebook.react.modules.network.CustomClientBuilder;
import com.facebook.react.modules.network.ReactCookieJarContainer;

import okhttp3.Cache;
import okhttp3.HttpUrl;
import okhttp3.OkHttpClient;
import okhttp3.Interceptor;
import okhttp3.CertificatePinner;
import okhttp3.JavaNetCookieJar;
import okhttp3.Request;
import okhttp3.Response;

import com.criticalblue.approovsdk.Approov;

import org.json.JSONObject;
import org.json.JSONException;

import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.lang.reflect.Method;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.net.CookieHandler;
import java.util.Arrays;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.Properties;
import java.util.Map;
import java.util.HashMap;
import java.util.List;
import java.util.ArrayList;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.regex.PatternSyntaxException;

// ApproovService wraps the underlying Approov SDK, provides network interceptors bridges to allow calls from Javascript
public class ApproovService extends ReactContextBaseJavaModule {
    // logging tag
    private static final String TAG = "ApproovService";

    /**
     * Interface for classes that want to be told when the Approov pins change.
     *
     * @deprecated all clients share one pin state that the service refreshes itself, so there is
     *             nothing to rebuild. Kept so existing native code compiles; listeners are still
     *             called after the service refreshes its pins.
     */
    @Deprecated
    public interface PinChangeListener {
        void approovPinsUpdated();
    }

    // listeners registered through the deprecated pin change API
    @SuppressWarnings("deprecation")
    private final List<PinChangeListener> pinChangeListeners = new java.util.concurrent.CopyOnWriteArrayList<>();

    // module name that defines how it is called from Javascript
    private static final String MODULE_NAME = "ApproovService";

    // optional configuration and properties files
    private static final String CONFIG_NAME = "approov.config";
    private static final String PROPS_NAME = "approov.props";

    // header that will be added to Approov enabled requests
    private static final String APPROOV_TOKEN_HEADER = "Approov-Token";

    // default header that will carry any optional Approov TraceID debug value from
    // the SDK
    private static final String APPROOV_TRACE_ID_HEADER = "Approov-TraceID";

    // any prefix to be added before the Approov token, such as "Bearer "
    private static final String APPROOV_TOKEN_PREFIX = "";

    // flag indicating whether the Approov SDK has been initialized - if not then no
    // Approov functionality is enabled
    private static boolean isInitialized = false;

    // any initial configuration used in order to detect a difference
    private static String initialConfig = null;

    // the ARC of the most recent token, secure string or custom JWT fetch made by this layer, or
    // empty if none carried one
    private static volatile String lastARC = "";

    // the application context used for certain framework calls
    private Context applicationContext;

    // true if the host app is debuggable, which gates forwarding of local development hosts
    private final boolean appDebuggable;

    // application config options
    private boolean useApproovStatusIfNoToken;

    /**
     * Sets the flag to indicate if the interceptor should proceed on network
     * failures and not add an Approov token and instead add the Approov status.
     * 
     * @param useApproovStatusIfNoToken is the flag value
     */
    public synchronized void setUseApproovStatusIfNoTokenInternal(boolean useApproovStatusIfNoToken) {
        this.useApproovStatusIfNoToken = useApproovStatusIfNoToken;
    }

    /**
     * Gets the flag that indicates if the interceptor should proceed on network
     * failures and not add an Approov token and instead add the Approov status.
     * 
     * @return true if the interceptor should proceed on network failures and not
     *         add an Approov token and instead add the Approov status
     */
    public synchronized boolean getUseApproovStatusIfNoToken() {
        return useApproovStatusIfNoToken;
    }

    // true if the logging should be suppressed for unknown (and excluded) URLs
    private boolean suppressLoggingUnknownURL;

    // true if verbose session metadata collection should be enabled. Android
    // does not currently emit the iOS-style session ledger, but this flag keeps
    // the JS API cross-platform safe.
    private boolean sessionMetadataCollectionEnabled;

    // token header, prefix and binding header applied from approov.props at launch, or null.
    // initialize() resets the runtime configuration to these instead of the built-in defaults,
    // so configuration from the bundled properties is not lost on the first JavaScript
    // initialize().
    private String launchTokenHeader;
    private String launchTokenPrefix;
    private String launchBindingHeader;

    // header to be used to send Approov tokens
    private String approovTokenHeader;

    // header used to send any optional Approov TraceID debug value provided by the
    // SDK
    private String approovTraceIDHeader;

    // any prefix String to be added before the transmitted Approov token
    private String approovTokenPrefix;

    // any header to be used for binding in Approov tokens or null if not set
    private String bindingHeader;

    // map of headers that should have their values substituted for secure strings,
    // mapped to their
    // required prefixes
    private Map<String, String> substitutionHeaders;

    // set of query parameters that may be substituted, specified by the key name,
    // mapped to their regex patterns
    private Map<String, Pattern> substitutionQueryParams;

    // set of URL regexs that should be excluded from any Approov protection, mapped
    // to the compiled Pattern
    private Map<String, Pattern> exclusionURLRegexs;

    // One pinning interceptor for the whole process, shared by every client and every service.
    // The SDK's pins are process-wide, so a client built before a React Native reload keeps
    // seeing the current pins. It has no reference to a service or ReactContext and does no SDK
    // work in its constructor.
    private static final ApproovPinningInterceptor pinningInterceptor = new ApproovPinningInterceptor();

    // The most recently created service. An ApproovInterceptor created for an earlier service
    // (in a client built before a reload) uses this one instead, so it neither keeps the old
    // service and its ReactContext alive nor works with stale configuration.
    private static volatile ApproovService latestService;

    // set when a newer service has been created, normally by a React Native reload
    private volatile boolean superseded;

    /**
     * Returns the most recently created service, or null if none has been created.
     */
    static ApproovService latest() {
        return latestService;
    }

    /**
     * Returns true once a newer service has been created, so this one no longer handles requests.
     */
    boolean isSuperseded() {
        return superseded;
    }

    // Log levels matching iOS/ApproovUtils and ApproovService.Log in JS
    static final int LOG_EXTREME = 0;
    static final int LOG_DEBUG = 1;
    static final int LOG_INFO = 2;
    static final int LOG_WARN = 3;
    static final int LOG_ERROR = 4;
    static final int LOG_NONE = 5;

    // Current log level (default to INFO). Volatile: set from the JS thread, read on OkHttp threads.
    private static volatile int currentLogLevel = LOG_INFO;

    // The mutator instance used to control ApproovService behavior. Marked volatile because
    // it is written from setServiceMutator/setServiceMutatorType and from the re-initialization
    // reset (the latter under synchronized (this)), but read by the interceptor on OkHttp
    // network threads through the static, unsynchronized getServiceMutator(). The instance
    // monitor held by the reset does not order those reads, so without volatile a request
    // racing a config-change re-initialization could keep using a stale custom mutator.
    private static volatile ApproovServiceMutator serviceMutator;

    static {
        serviceMutator = buildDefaultServiceMutator();
    }

    /**
     * Builds the React Native default service mutator. This is the standard
     * pass-through mutator: requests are protected with an Approov token and
     * pinning as usual, and are forwarded unsigned. HTTP Message Signing is
     * opt-in and is selected with {@link #setServiceMutatorType(double, boolean, String, Promise)}
     * or by installing {@link ApproovDefaultMessageSigning} through
     * {@link #setServiceMutator(ApproovServiceMutator)}.
     *
     * @return the default service mutator
     */
    private static ApproovServiceMutator buildDefaultServiceMutator() {
        return ApproovServiceMutator.DEFAULT;
    }

    /**
     * Sentinel mask value selecting the built-in default mutator rather than a
     * {@link PolicyMutator}. Passed from JavaScript as {@code MutatorPreset.DEFAULT}
     * to {@link #setServiceMutatorType(double, boolean, String, Promise)} to restore the
     * out-of-box pass-through mutator, which does not sign requests.
     */
    public static final int MUTATOR_PRESET_DEFAULT = -1;

    /**
     * Sets the ApproovServiceMutator instance to handle configurations.
     *
     * @param mutator is the ApproovServiceMutator to use
     */
    public static void setServiceMutator(ApproovServiceMutator mutator) {
        if (mutator == null) {
            mutator = buildDefaultServiceMutator();
        }
        serviceMutator = mutator;
        log(LOG_DEBUG, TAG, "Applied ApproovServiceMutator: " + mutator.toString());
    }

    /**
     * Gets the active service mutator instance.
     *
     * @return the service mutator instance (never null)
     */
    public static ApproovServiceMutator getServiceMutator() {
        return serviceMutator;
    }

    /**
     * Gets the service mutator for a request: the one tagged on it when the application
     * interceptor first processed it, or the active one if it carries none.
     *
     * @param request is the request
     * @return the service mutator for the request (never null)
     */
    static ApproovServiceMutator mutatorFor(Request request) {
        ApproovServiceMutator mutator = request.tag(ApproovServiceMutator.class);
        return (mutator != null) ? mutator : getServiceMutator();
    }

    /**
     * Selects the active service mutator from JavaScript.
     *
     * <p>A {@code mask} equal to {@link #MUTATOR_PRESET_DEFAULT} restores the
     * built-in pass-through mutator, exactly as the static initializer configures
     * it; requests are forwarded unsigned and the {@code sign} flag is not
     * applicable in that case. Any other value installs a
     * {@link PolicyMutator} driven by that proceed bitmask (see the
     * {@code PolicyMutator.BIT_*} constants).
     *
     * <p>This call uses replace semantics: the newly built mutator wholly replaces
     * any previously-installed mutator; it does not wrap or compose with it.
     *
     * @param maskDouble the proceed bitmask (bridged as a double), or
     *                   {@link #MUTATOR_PRESET_DEFAULT} to restore the default
     * @param signatureMode {@code "account"} to produce the account signature,
     *                   {@code "both"} for the install and the account signatures,
     *                   anything else (normally {@code "install"}) for the install
     *                   signature; ignored when {@code sign} is false or for
     *                   {@link #MUTATOR_PRESET_DEFAULT}
     * @param sign       {@code true} to HTTP Message Sign the processed request,
     *                   {@code false} to proceed per the mask and forward the
     *                   request unsigned; ignored for
     *                   {@link #MUTATOR_PRESET_DEFAULT}
     * @param promise    resolved with null on success, rejected on error
     */
    @ReactMethod
    public void setServiceMutatorType(double maskDouble, boolean sign, String signatureMode, Promise promise) {
        try {
            // The mask is bridged from JavaScript as a double. Reject any value that is
            // not a finite, integral, 32-bit quantity before narrowing to int: a
            // fractional value (e.g. 1.5), NaN/Infinity, or an out-of-range magnitude
            // would otherwise be silently truncated or coerced by the (int) cast and
            // could install a policy other than the one the caller intended. This is
            // security-relevant: the mask decides which failure statuses may proceed.
            if (Double.isNaN(maskDouble) || Double.isInfinite(maskDouble)
                    || maskDouble != Math.floor(maskDouble)
                    || maskDouble < Integer.MIN_VALUE || maskDouble > Integer.MAX_VALUE) {
                promise.reject("setServiceMutatorType",
                        "invalid mutator mask: expected a finite 32-bit integer bitmask, got " + maskDouble);
                return;
            }
            int mask = (int) maskDouble;
            // Reject undefined bits. Only PolicyMutator.ALL_BITS name a token-fetch status;
            // a mask carrying any other bit (e.g. 1 << 11) grants PROCEED to nothing and
            // would install a policy that silently BLOCKs every failure status. Fail loudly
            // instead, so a caller's typo cannot masquerade as a deliberate block-all policy.
            if (mask != MUTATOR_PRESET_DEFAULT && (mask & ~PolicyMutator.ALL_BITS) != 0) {
                promise.reject("setServiceMutatorType",
                        "invalid mutator mask: undefined bits set (allowed bits 0-10, mask 0x"
                                + Integer.toHexString(PolicyMutator.ALL_BITS) + "), got 0x"
                                + Integer.toHexString(mask));
                return;
            }
            if (mask == MUTATOR_PRESET_DEFAULT) {   // restore out-of-box default mutator (sign flag N/A)
                setServiceMutator(null);
            } else {
                setServiceMutator(new PolicyMutator(mask, sign, signatureMode));
            }
            log(LOG_DEBUG, TAG, "setServiceMutatorType mask=" + Integer.toBinaryString(mask) + " sign=" + sign);
            promise.resolve(null);
        } catch (Exception e) {
            promise.reject("setServiceMutatorType", e.getMessage(), e);
        }
    }

    // a call into the installed service mutator
    interface MutatorHook<T> {
        T call() throws ApproovException;
    }

    // the exceptions raised by the standard request decisions during the mutator hook call in
    // progress on this thread, or null outside a hook call
    private static final ThreadLocal<Set<Throwable>> standardDecisions = new ThreadLocal<>();

    /**
     * Records an exception raised by a standard request decision (the interface defaults of
     * ApproovServiceMutator and the decisions of PolicyMutator) during the hook call in progress on
     * this thread, so that callMutator recognizes it whether the installed mutator inherited or
     * called the decision. Outside a hook call it only returns the exception.
     *
     * @param e is the exception the decision raises
     * @return the exception, to be thrown
     */
    static <E extends ApproovException> E standardDecision(E e) {
        Set<Throwable> made = standardDecisions.get();
        if (made != null)
            made.add(e);
        return e;
    }

    /**
     * Converts a runtime exception thrown by a service mutator hook into the layer's network
     * exception and logs it at error level, naming the hook. OkHttp rethrows an unchecked exception
     * from an interceptor on its dispatcher thread, which ends the app, so the exception must fail
     * only the request. Only the exception class is logged, as a message can quote a header value.
     *
     * @param hook is the name of the hook that failed
     * @param e is the exception the hook threw
     * @return the exception that fails the request, with the original as its cause
     */
    static ApproovException mutatorFailure(String hook, RuntimeException e) {
        String message = "ApproovServiceMutator." + hook + " failed: " + e.getClass().getName();
        log(LOG_ERROR, TAG, message);
        return new ApproovException(message, e);
    }

    /**
     * Logs an abort by an app's own service mutator hook at error level, naming the hook, and gives
     * back the exception unchanged so that the request fails with it. Only the exception class is
     * logged, as a message can quote a header value.
     *
     * @param hook is the name of the hook that aborted the request
     * @param e is the exception the hook threw
     * @return the same exception, to be thrown
     */
    static ApproovException mutatorAbort(String hook, ApproovException e) {
        log(LOG_ERROR, TAG, "ApproovServiceMutator." + hook + " aborted the request: " + e.getClass().getName());
        return e;
    }

    /**
     * Calls a hook of the installed service mutator on the request path. An exception raised by a
     * standard decision may be ignored, in which case null is returned. This is used where the
     * standard decisions never abort a request but an app's own hook may, such as for a token
     * fetch failure for a host that is not an Approov API domain. A runtime exception from the hook
     * fails the request (see mutatorFailure).
     *
     * @param hook is the name of the hook, for the log
     * @param call is the call into the mutator
     * @param ignoreStandard is true if an exception raised by a standard decision is to be ignored
     * @return the result of the hook, or null if an exception raised by a standard decision was ignored
     * @throws ApproovException if the hook throws one that is not ignored, or a runtime exception
     */
    static <T> T callMutator(String hook, MutatorHook<T> call, boolean ignoreStandard) throws ApproovException {
        Set<Throwable> previous = standardDecisions.get();
        Set<Throwable> made = Collections.newSetFromMap(new IdentityHashMap<Throwable, Boolean>());
        standardDecisions.set(made);
        try {
            return call.call();
        } catch (ApproovException e) {
            if (made.contains(e)) {
                if (ignoreStandard)
                    return null;
                throw e;
            }
            throw mutatorAbort(hook, e);
        } catch (RuntimeException e) {
            throw mutatorFailure(hook, e);
        } finally {
            if (previous == null)
                standardDecisions.remove();
            else
                standardDecisions.set(previous);
        }
    }

    /**
     * Determines if a host is an Approov API domain, that is a key of the SDK public-key-sha256 pin
     * set other than the "*" managed trust roots key, compared without regard to case and ignoring
     * one trailing dot. An empty pin set, or one the SDK fails to provide, lists no host. This only
     * decides what happens to a request whose token fetch failed, as one to a host that is not
     * listed is sent untouched unless the app's own mutator aborts it.
     *
     * @param host is the request host
     * @return true if the host is a key of the pin set, false otherwise
     */
    static boolean isApproovApiHost(String host) {
        Map<String, List<String>> pins;
        try {
            pins = Approov.getPins("public-key-sha256");
        } catch (RuntimeException e) {
            // a pin set that cannot be read lists no host
            log(LOG_ERROR, TAG, "Approov SDK getPins failed: " + e);
            return false;
        }
        if (pins == null)
            return false;
        String wanted = normalizeHost(host);
        for (String domain : pins.keySet()) {
            if ((domain != null) && !domain.equals("*") && normalizeHost(domain).equals(wanted))
                return true;
        }
        return false;
    }

    // normalizes a host as the pins are looked up, in lowercase with one trailing dot removed
    static String normalizeHost(String host) {
        String lower = host.toLowerCase(Locale.ROOT);
        return lower.endsWith(".") ? lower.substring(0, lower.length() - 1) : lower;
    }

    /**
     * Fetches an Approov token for the given URL.
     *
     * @param url is the URL giving the domain for the token fetch
     * @return the token fetch result
     */
    public Approov.TokenFetchResult fetchApproovTokenAndWait(String url) {
        return Approov.fetchApproovTokenAndWait(url);
    }

    /**
     * Sets the log level for Approov logging.
     *
     * @param level is the log level to set
     */
    @ReactMethod
    public void setLogLevel(int level) {
        currentLogLevel = level;
        log(LOG_INFO, TAG, "setLogLevel " + level);
    }

    static void log(int level, String tag, String msg) {
        log(level, tag, msg, null);
    }

    // set once the first request forwarded before initialize() has been reported, so the
    // warning is not repeated for every early request (including Metro's own dev traffic)
    private final AtomicBoolean uninitializedForwardReported = new AtomicBoolean(false);

    /**
     * Reports a request forwarded before initialize() completed, through the level-gated
     * logger: a WARN with the guidance for the first such request, DEBUG for the rest.
     *
     * @param tag the logging tag
     * @param url the forwarded URL
     */
    void logUninitializedForward(String tag, String url) {
        if (uninitializedForwardReported.compareAndSet(false, true))
            log(LOG_WARN, tag, "uninitialized forwarded (await ApproovService.initialize() before protected requests): " + url);
        else
            log(LOG_DEBUG, tag, "uninitialized forwarded: " + url);
    }

    // set once the first request forwarded in bypass mode has been reported
    private final AtomicBoolean bypassForwardReported = new AtomicBoolean(false);

    /**
     * Reports a request forwarded unprotected because Approov is disabled (bypass mode): INFO for
     * the first such request, so it shows in production logs, DEBUG for the rest.
     *
     * @param tag the logging tag
     * @param url the forwarded URL
     */
    void logBypassForward(String tag, String url) {
        int level = bypassForwardReported.compareAndSet(false, true) ? LOG_INFO : LOG_DEBUG;
        log(level, tag, "Approov disabled (bypass mode) - forwarding request unprotected: " + url);
    }

    /**
     * The single level-gated sink for every native log line in this layer, so setLogLevel
     * controls all of them. Other classes call it instead of android.util.Log.
     */
    static void log(int level, String tag, String msg, Throwable tr) {
        if (level < currentLogLevel)
            return;

        if (tr == null) {
            switch (level) {
                case LOG_EXTREME:
                    Log.v(tag, msg);
                    break;
                case LOG_DEBUG:
                    Log.d(tag, msg);
                    break;
                case LOG_INFO:
                    Log.i(tag, msg);
                    break;
                case LOG_WARN:
                    Log.w(tag, msg);
                    break;
                case LOG_ERROR:
                    Log.e(tag, msg);
                    break;
                default:
                    Log.i(tag, msg);
                    break;
            }
        } else {
            switch (level) {
                case LOG_EXTREME:
                    Log.v(tag, msg, tr);
                    break;
                case LOG_DEBUG:
                    Log.d(tag, msg, tr);
                    break;
                case LOG_INFO:
                    Log.i(tag, msg, tr);
                    break;
                case LOG_WARN:
                    Log.w(tag, msg, tr);
                    break;
                case LOG_ERROR:
                    Log.e(tag, msg, tr);
                    break;
                default:
                    Log.i(tag, msg, tr);
                    break;
            }
        }
    }

    @Override
    public String getName() {
        return MODULE_NAME;
    }

    /**
     * Loads the optional Approov configuration from a file.
     * 
     * @return String of the configuration or null if not present
     */
    private String loadApproovConfig() {
        String config;
        try {
            InputStream stream = applicationContext.getAssets().open(CONFIG_NAME);
            BufferedReader reader = new BufferedReader(new InputStreamReader(stream, "UTF-8"));
            config = reader.readLine();
            reader.close();
            log(LOG_INFO, TAG, "Approov configuration read from assets file " + CONFIG_NAME);
        } catch (IOException e) {
            config = null;
        }
        return config;
    }

    /**
     * Loads the optional Approov properties from a file.
     * 
     * @return Properties if present or null otherwise
     */
    private Properties loadApproovProps() {
        Properties props = new Properties();
        try {
            props.load(applicationContext.getAssets().open(PROPS_NAME));
            log(LOG_INFO, TAG, "Approov properties read from assets file " + PROPS_NAME);
        } catch (Exception e) {
            props = null;
        }
        return props;
    }

    /**
     * Configures any special version of the "rn-fetch-blob" package to add Approov
     * protection. This requires a special fork of the
     * package that adds a method that can set a custom client builder.
     * 
     * @param clientBuilder is the Approov enabled client builder that should be
     *                      used
     */
    private void configureRNFetchBlobIfFound(ApproovClientBuilder clientBuilder) {
        try {
            // find the class we want to use
            Class<?> clazz = Class.forName("com.RNFetchBlob.RNFetchBlob");

            // call the "getInstance" method on the class by reflection
            Class<?>[] ctypes = { ReactApplicationContext.class };
            Object[] cparams = new Object[] { applicationContext };
            Method cmethod = clazz.getMethod("getInstance", ctypes);
            Object instance = cmethod.invoke(null, cparams);

            // call the special "addCustomClientBuilder" method on the instance with the
            // Approov
            // client builder so that Approov protection is added to RNFetchBlob
            Class<?>[] itypes = { NetworkingModule.CustomClientBuilder.class };
            Object[] iparams = new Object[] { clientBuilder };
            Method imethod = clazz.getMethod("addCustomClientBuilder", itypes);
            imethod.invoke(instance, iparams);
            log(LOG_INFO, TAG, "rn-fetch-blob package found and Approov protection added");
        } catch (ClassNotFoundException e) {
            log(LOG_DEBUG, TAG, "rn-fetch-blob package not installed");
        } catch (Exception e) {
            log(LOG_WARN, TAG,
                    "The installed version of the rn-fetch-blob package is not compatible with Approov, so any fetch-blob requests will not be protected by Approov. See the Approov react native quickstart for more information.");
        }
    }

    /**
     * Creates a new ApproovService that wraps the underlying Approov SDK and
     * provides a bridge
     * to Javascript methods.
     * 
     * @param reactContext is the application context to be used for certain
     *                     framework calls
     */
    public ApproovService(ReactApplicationContext reactContext) {
        // initialize the service state
        super(reactContext);
        applicationContext = reactContext;
        appDebuggable = isDebuggable(reactContext);
        suppressLoggingUnknownURL = false;
        sessionMetadataCollectionEnabled = true;
        approovTokenHeader = APPROOV_TOKEN_HEADER;
        approovTraceIDHeader = APPROOV_TRACE_ID_HEADER;
        approovTokenPrefix = APPROOV_TOKEN_PREFIX;
        bindingHeader = null;
        substitutionHeaders = new HashMap<>();
        substitutionQueryParams = new HashMap<>();
        exclusionURLRegexs = new HashMap<>();

        // load any configuration and use it to initialize the SDK
        String config = loadApproovConfig();
        if (config != null) {
            // initialize the Approov SDK
            try {
                if (!config.isEmpty()) {
                    Approov.initialize(applicationContext, config, "auto", null);
                    Approov.setUserProperty("approov-react-native");
                }
                initialConfig = config;
                isInitialized = true;
                if (isApproovEnabled()) {
                    log(LOG_INFO, TAG, "initialized on launch on deviceID " + Approov.getDeviceID());
                } else {
                    log(LOG_INFO, TAG, "initialized on launch without Approov SDK");
                }
            } catch (IllegalArgumentException e) {
                log(LOG_ERROR, TAG, "initialization failed with IllegalArgument: " + e.getMessage());
            } catch (IllegalStateException e) {
                log(LOG_ERROR, TAG, "initialization failed with IllegalState: " + e.getMessage());
            }

            // load any properties and apply them
            Properties props = loadApproovProps();
            if (props != null) {
                // set any alternative token header name and prefix
                String header = props.getProperty("token.name");
                if ((header != null) && (header.length() != 0)) {
                    String prefix = props.getProperty("token.prefix");
                    if (prefix == null)
                        prefix = "";
                    setTokenHeader(header, prefix);
                    launchTokenHeader = header;
                    launchTokenPrefix = prefix;
                }

                // set any token binding header
                String bindingHeader = props.getProperty("binding.name");
                if ((bindingHeader != null) && (bindingHeader.length() != 0)) {
                    setBindingHeader(bindingHeader);
                    launchBindingHeader = bindingHeader;
                }
            }
        } else
            log(LOG_INFO, TAG, "started");

        // Publish this service to interceptors of clients built before a reload only now that its
        // configuration is complete: a request reading a half-built service would find no header
        // maps and throw inside OkHttp, ending the app. The volatile write also makes every field
        // set above visible to them.
        ApproovService previous = latestService;
        latestService = this;
        if ((previous != null) && (previous != this))
            previous.superseded = true;

        // Load initial pins once, including when a recreated service inherits initialized SDK
        // state. Client builders only attach this shared interceptor and never query the SDK.
        rebuildPins();

        // Register Approov protection in the React Native networking stack in two places: the
        // OkHttpClientFactory, which builds the NetworkingModule's client and any client made
        // with OkHttpClientProvider.createClient(), and the custom client builder hook, which
        // React Native applies to every fetch() request.
        ApproovClientBuilder clientBuilder = new ApproovClientBuilder(this, null);

        // --- OkHttpClientFactory ---
        // Capture any existing factory set by another SDK so we can chain through it.
        OkHttpClientFactory existingFactory = readInstalledOkHttpClientFactory();
        if (existingFactory != null)
            log(LOG_DEBUG, TAG, "found existing OkHttpClientFactory: " + existingFactory.getClass().getName());

        // If the installed factory is one WE registered previously (e.g. the RN context was
        // recreated by an OTA reload, or a recovery via updateClientFactory), do NOT wrap it
        // again: chaining a new Approov factory onto the old one on every reload retains every
        // previous ApproovService and its ReactContext (a leak), and re-adds a stale interceptor.
        // Unwrap to the underlying non-Approov factory and replace our own layer instead.
        OkHttpClientFactory underlyingFactory = existingFactory;
        while (underlyingFactory instanceof ApproovOwnedFactory)
            underlyingFactory = ((ApproovOwnedFactory) underlyingFactory).wrappedFactory();

        ApproovOkHttpClientFactory factory = new ApproovOkHttpClientFactory(underlyingFactory, clientBuilder);
        OkHttpClientProvider.setOkHttpClientFactory(factory);

        // Retire whichever Approov factory was installed before, wherever it now sits: a third
        // party may have wrapped it since, putting it below the reach of the unwrap above. A
        // retired factory passes straight through to what it wraps and drops its references to
        // the old ApproovService, so nothing retains the previous ReactContext.
        retirePreviousFactory(factory);
        log(LOG_INFO, TAG, "registered Approov via OkHttpClientFactory");

        // --- Custom client builder hook ---
        try {
            // React Native applies this hook PER REQUEST, on a newBuilder() of the module's
            // client, so it must be preserved rather than replaced: another SDK (e.g. New
            // Relic) registers its own request customisation here. Read the previously
            // registered builder and wrap it. If that previous builder is one of ours from an
            // earlier context (reload), unwrap to the non-Approov builder underneath so we
            // replace our own layer instead of chaining it (same reasoning as the factory).
            // This hook gets its OWN ApproovClientBuilder, distinct from the factory path's:
            // the factory-built module client already carries our interceptor, and a single
            // shared builder wrapping the other SDK's hook would apply that hook twice per
            // request (once via the factory, once via this hook).
            CustomClientBuilder previousBuilder = readInstalledCustomClientBuilder();
            while (previousBuilder instanceof ApproovClientBuilder)
                previousBuilder = ((ApproovClientBuilder) previousBuilder).getWrappedBuilder();
            if (previousBuilder != null)
                log(LOG_DEBUG, TAG, "found existing custom client builder: " + previousBuilder.getClass().getName());
            ApproovClientBuilder hookBuilder = ApproovClientBuilder.wrapping(this, previousBuilder);

            // React Native gives the NetworkingModule client an HTTP cache, but a client from
            // our factory has none. This hook runs only for NetworkingModule requests, so it
            // is the place to add the cache back without giving one to other clients.
            hookBuilder.setHttpCacheDirectory(httpCacheDirectory(getReactApplicationContext()));

            // React Native 0.76 and later declare this as a public static method taking the
            // top-level CustomClientBuilder, which ApproovClientBuilder implements.
            NetworkingModule.setCustomClientBuilder(hookBuilder);

            // retire the previously registered Approov hook wherever it now sits (see the
            // factory path above)
            ApproovClientBuilder previousHook = lastInstalledHook.getAndSet(hookBuilder);
            if ((previousHook != null) && (previousHook != hookBuilder))
                previousHook.retire();
            log(LOG_DEBUG, TAG, "registered Approov via setCustomClientBuilder"
                    + (previousBuilder != null ? " (wrapping existing builder)" : ""));
        } catch (Exception | LinkageError e) {
            log(LOG_WARN, TAG, "setCustomClientBuilder failed: " + e);
        }

        // add the Approov client builder to any rn-fetch-blob instances
        configureRNFetchBlobIfFound(clientBuilder);
    }

    // ---- reflection over React Native fields that were renamed across versions ----

    // resolved fields keyed by class#name; a Field is stable for the life of the process
    private static final Map<String, Field> resolvedFields = new ConcurrentHashMap<>();

    /**
     * Resolves the first of the candidate names declared as a field on the class, made
     * accessible and cached. Callers pass every name a React Native version has used
     * (e.g. sFactory then factory, mClient then client).
     *
     * @throws NoSuchFieldException if the class declares none of the names
     */
    private static Field resolveField(Class<?> type, String... names) throws NoSuchFieldException {
        for (String name : names) {
            String key = type.getName() + "#" + name;
            Field field = resolvedFields.get(key);
            if (field == null) {
                try {
                    field = type.getDeclaredField(name);
                } catch (NoSuchFieldException tryNext) {
                    continue;
                }
                field.setAccessible(true);
                resolvedFields.put(key, field);
            }
            return field;
        }
        throw new NoSuchFieldException(type.getName() + " declares none of " + Arrays.toString(names));
    }

    /**
     * Reads a class-level value: a static field, or, when the field is an instance property of
     * a Kotlin object, that property on the object's INSTANCE singleton. Which of the two applies
     * is decided from the field's modifiers, not by interpreting an exception.
     */
    private static Object readClassLevelField(Class<?> type, String... names) throws Exception {
        Field field = resolveField(type, names);
        if (Modifier.isStatic(field.getModifiers()))
            return field.get(null);
        Field instance = resolveField(type, "INSTANCE");
        return field.get(instance.get(null));
    }

    /**
     * Reads the OkHttpClientFactory currently installed on OkHttpClientProvider, if any. The
     * backing field was "sFactory" while OkHttpClientProvider was a Java class (RN &lt;= 0.78)
     * and "factory" after it became a Kotlin object (RN &gt;= 0.79). Returning null here would
     * make the caller silently discard another SDK's factory (and its interceptors/config).
     *
     * @return the installed factory, or null if none / not readable
     */
    private OkHttpClientFactory readInstalledOkHttpClientFactory() {
        try {
            return (OkHttpClientFactory) readClassLevelField(OkHttpClientProvider.class, "factory", "sFactory");
        } catch (Exception e) {
            log(LOG_WARN, TAG, "could not read the installed OkHttpClientFactory: " + e.getMessage());
            return null;
        }
    }

    /**
     * Reads the custom client builder currently registered on the NetworkingModule, if any
     * ("customClientBuilder" on the Kotlin NetworkingModule, "mCustomClientBuilder" on older
     * Java versions).
     */
    private CustomClientBuilder readInstalledCustomClientBuilder() {
        try {
            Object installed = readClassLevelField(NetworkingModule.class, "customClientBuilder", "mCustomClientBuilder");
            return (installed instanceof CustomClientBuilder) ? (CustomClientBuilder) installed : null;
        } catch (Exception e) {
            log(LOG_WARN, TAG, "could not read the registered custom client builder: " + e.getMessage());
            return null;
        }
    }

    /**
     * The NetworkingModule field holding the client it uses for fetch(): "client" on the
     * Kotlin NetworkingModule (RN 0.73+), "mClient" on older Java versions. Shared by every
     * read and write of that field so a future rename is fixed in one place.
     */
    private static Field networkingModuleClientField() throws NoSuchFieldException {
        return resolveField(NetworkingModule.class, "client", "mClient");
    }

    /**
     * Keeps cookie handling connected to the active NetworkingModule when recovery discards
     * other client settings. A fresh container alone would lose the handler that RN already
     * installed during initialize(). With no module yet, RN will initialize the new container.
     */
    private static CookieJarContainer networkingCookieJar(NetworkingModule module)
            throws ReflectiveOperationException {
        if (module == null)
            return new ReactCookieJarContainer();
        Field containerField = resolveField(NetworkingModule.class, "cookieJarContainer", "mCookieJarContainer");
        CookieJarContainer container = (CookieJarContainer) containerField.get(module);
        if (container == null) {
            // Newer RN allows construction with a non-RN cookie jar. Repair that case by
            // connecting the module's existing handler and recording the container so RN's
            // initialize/invalidate lifecycle continues to manage it.
            container = new ReactCookieJarContainer();
            CookieHandler handler = (CookieHandler) resolveField(NetworkingModule.class,
                    "cookieHandler", "mCookieHandler").get(module);
            container.setCookieJar(new JavaNetCookieJar(handler));
            containerField.set(module, container);
        }
        return container;
    }

    /**
     * Returns the OkHttpClient the NetworkingModule is actually using for fetch(), or null if
     * it cannot be obtained.
     */
    private OkHttpClient getNetworkingModuleClient() {
        try {
            NetworkingModule networkingModule = getReactApplicationContext().getNativeModule(NetworkingModule.class);
            if (networkingModule == null)
                return null;
            Object client = networkingModuleClientField().get(networkingModule);
            return (client instanceof OkHttpClient) ? (OkHttpClient) client : null;
        } catch (Exception e) {
            return null;
        }
    }

    // ---- diagnostics ----

    /**
     * Forms the builder a fetch() request would actually run through, the way the
     * NetworkingModule does it: the module's own client (or the provider's client if that
     * cannot be read), then the registered custom client builder applied to a newBuilder() of
     * it. Inspecting only the module's client field (or the provider's cached singleton) misses
     * protection delivered through that per-request hook, and vice versa. The builder is
     * inspected directly and never built, so no client (connection pool, dispatcher) is
     * allocated for a diagnostic. The registered callback is executed because only its result
     * shows what a request really carries; if it throws, the diagnostic rejects.
     */
    private OkHttpClient.Builder effectiveRequestBuilder() {
        OkHttpClient base = getNetworkingModuleClient();
        if (base == null)
            base = OkHttpClientProvider.getOkHttpClient();
        OkHttpClient.Builder builder = base.newBuilder();
        ApproovClientBuilder.applyCustomClientBuilder(readInstalledCustomClientBuilder(), builder);
        return builder;
    }

    /**
     * Returns true if the token interceptor is on the application chain of the builder. This
     * is the one detection rule every diagnostic uses.
     */
    private static boolean hasApproovInterceptor(OkHttpClient.Builder builder) {
        for (Interceptor interceptor : builder.interceptors())
            if (interceptor instanceof ApproovInterceptor)
                return true;
        return false;
    }

    // ---- the HTTP cache of the NetworkingModule ----

    // the size React Native uses for the HTTP cache of its NetworkingModule client
    private static final long HTTP_CACHE_SIZE = 10L * 1024 * 1024;

    // React Native keeps its own cache in "http-cache". A client that React Native built before
    // Approov registered can still have a Cache open there, and OkHttp does not allow two
    // Cache instances on one directory, so this cache has its own directory.
    private static final String HTTP_CACHE_DIRECTORY = "approov-http-cache";

    // the one HTTP cache of the process, created on first use
    private static Cache httpCache;

    /**
     * Marks a client that the Approov factory built from the React Native default, which has no
     * HTTP cache. It does nothing to a request.
     */
    static final class ReactNativeDefaultClientMarker implements Interceptor {
        static final ReactNativeDefaultClientMarker INSTANCE = new ReactNativeDefaultClientMarker();

        private ReactNativeDefaultClientMarker() {
        }

        @Override
        public Response intercept(Chain chain) throws IOException {
            return chain.proceed(chain.request());
        }
    }

    /**
     * Returns the directory for the HTTP cache, or null if the context has no cache directory.
     */
    static File httpCacheDirectory(Context context) {
        Context applicationContext = (context != null) ? context.getApplicationContext() : null;
        File cacheDirectory = (applicationContext != null) ? applicationContext.getCacheDir() : null;
        return (cacheDirectory != null) ? new File(cacheDirectory, HTTP_CACHE_DIRECTORY) : null;
    }

    /**
     * Returns the HTTP cache shared by every request of the NetworkingModule. There is one
     * instance for the process, because OkHttp does not allow two on one directory.
     */
    static synchronized Cache sharedHttpCache(File directory) {
        // the directory of the first call is used: there is one app cache directory per process
        if (httpCache == null)
            httpCache = new Cache(directory, HTTP_CACHE_SIZE);
        return httpCache;
    }

    // ---- the factories Approov installs ----

    /**
     * A factory Approov installed. A later registration (the RN context recreated by an OTA
     * reload, or a recovery via updateClientFactory) recognises these to unwrap rather than
     * chain, and retires the previously installed one wherever it now sits, so no earlier
     * ApproovService or ReactContext is retained.
     */
    private interface ApproovOwnedFactory extends OkHttpClientFactory {
        /** The non-Approov factory beneath this one, or null for the RN default. */
        OkHttpClientFactory wrappedFactory();

        /** Drops this factory's Approov protection and references; it then passes straight through. */
        void retire();
    }

    // the Approov factory most recently installed, so a later registration can retire it
    private static final AtomicReference<ApproovOwnedFactory> lastInstalledFactory = new AtomicReference<>();

    // the Approov custom client builder most recently registered, likewise
    private static final AtomicReference<ApproovClientBuilder> lastInstalledHook = new AtomicReference<>();

    private static void retirePreviousFactory(ApproovOwnedFactory current) {
        ApproovOwnedFactory previous = lastInstalledFactory.getAndSet(current);
        if ((previous != null) && (previous != current))
            previous.retire();
    }

    /**
     * The OkHttpClientFactory that layers Approov protection on top of any factory previously
     * installed by another SDK.
     */
    private static final class ApproovOkHttpClientFactory implements ApproovOwnedFactory {
        // the underlying non-Approov factory this one wraps, or null to start from the RN default
        private final OkHttpClientFactory wrappedFactory;
        // the builder that applies Approov protection (interceptor + pinning); null once retired
        private volatile ApproovClientBuilder clientBuilder;

        ApproovOkHttpClientFactory(OkHttpClientFactory wrappedFactory, ApproovClientBuilder clientBuilder) {
            this.wrappedFactory = wrappedFactory;
            this.clientBuilder = clientBuilder;
        }

        @Override
        public OkHttpClientFactory wrappedFactory() {
            return wrappedFactory;
        }

        @Override
        public void retire() {
            clientBuilder = null;
        }

        @Override
        public OkHttpClient createNewNetworkModuleClient() {
            OkHttpClient.Builder builder;
            if (wrappedFactory != null) {
                builder = wrappedFactory.createNewNetworkModuleClient().newBuilder();
            } else {
                // The factory cannot tell which caller the client is for, so it cannot give
                // only the NetworkingModule the HTTP cache that React Native would. Mark the
                // client instead: the per-request hook adds the cache to a marked client.
                builder = OkHttpClientProvider.createClientBuilder();
                builder.addInterceptor(ReactNativeDefaultClientMarker.INSTANCE);
            }
            ApproovClientBuilder current = clientBuilder;
            if (current != null)
                current.apply(builder);
            return builder.build();
        }
    }

    /**
     * The configuration preserved by recovery, with Approov interceptors and pins removed.
     * This factory holds no Approov protection to retire. A new service can wrap it to install
     * its own protection while retaining the customer's other client settings.
     */
    private static final class ApproovBaseClientFactory implements OkHttpClientFactory {
        private final OkHttpClient client;

        ApproovBaseClientFactory(OkHttpClient client) {
            this.client = client;
        }

        @Override
        public OkHttpClient createNewNetworkModuleClient() {
            return client;
        }
    }

    /**
     * The factory installed by updateClientFactory. It serves the protected snapshot until
     * superseded, then releases it and serves the base configuration to any remaining wrapper.
     * Unwrapping returns that same base without retaining the old Approov interceptor/service.
     */
    private static final class ApproovRecoveredClientFactory implements ApproovOwnedFactory {
        private final ApproovBaseClientFactory baseFactory;
        private volatile OkHttpClient client;

        ApproovRecoveredClientFactory(OkHttpClient baseClient, OkHttpClient client) {
            this.baseFactory = new ApproovBaseClientFactory(baseClient);
            this.client = client;
        }

        @Override
        public OkHttpClientFactory wrappedFactory() {
            return baseFactory;
        }

        @Override
        public void retire() {
            client = baseFactory.createNewNetworkModuleClient();
        }

        @Override
        public OkHttpClient createNewNetworkModuleClient() {
            return client;
        }
    }

    /**
     * Checks if the Approov interceptor is currently active in the React Native
     * networking stack by inspecting the actual OkHttpClient interceptor chain.
     *
     * @param promise to be fulfilled with the boolean result
     */
    @ReactMethod
    public void isInterceptorActive(Promise promise) {
        try {
            // Inspect the EFFECTIVE per-request client (module client + registered custom
            // client builder), not the provider's cached singleton and not the module's client
            // field alone: the cached client can carry the interceptor while the live request
            // path does not, and the module's field lacks any protection that React Native
            // adds per request through the custom client builder hook.
            promise.resolve(hasApproovInterceptor(effectiveRequestBuilder()));
        } catch (Exception e) {
            promise.reject("isInterceptorActive", "Error: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Refresh shared pins on initialization or an SDK configuration update. Holds the service
     * monitor, like the commit in initialize(), so a refresh cannot interleave with that commit
     * and install pins for the enabled state it is replacing.
     */
    public void rebuildPins() {
        synchronized (this) {
            pinningInterceptor.rebuildPins(this);
        }
        // outside the monitor, so a listener cannot block requests
        notifyPinChangeListeners();
    }

    /**
     * Adds a pin change listener that is called after the service refreshes its pins.
     *
     * @param listener is the pin change listener
     * @deprecated see {@link PinChangeListener}
     */
    @Deprecated
    public void addPinChangeListener(PinChangeListener listener) {
        if (listener != null)
            pinChangeListeners.add(listener);
    }

    /**
     * Gets all of the pin change listeners.
     *
     * @return a copy of the registered listeners
     * @deprecated see {@link PinChangeListener}
     */
    @Deprecated
    public List<PinChangeListener> getPinChangeListeners() {
        return new ArrayList<>(pinChangeListeners);
    }

    /**
     * Calls every registered pin change listener.
     *
     * @deprecated see {@link PinChangeListener}
     */
    @Deprecated
    public void notifyPinChangeListeners() {
        for (PinChangeListener listener : pinChangeListeners)
            listener.approovPinsUpdated();
    }

    /**
     * Formerly started the startup wait before initialization. There is no startup wait any more.
     *
     * @deprecated await ApproovService.initialize() before protected requests instead
     */
    @Deprecated
    public void setEarliestNetworkRequestTime() {
    }

    /**
     * Formerly returned the end of the startup wait. There is no startup wait any more.
     *
     * @return always 0, meaning requests are not delayed
     * @deprecated await ApproovService.initialize() before protected requests instead
     */
    @Deprecated
    public long getEarliestNetworkRequestTime() {
        return 0;
    }

    ApproovPinningInterceptor getPinningInterceptor() {
        return pinningInterceptor;
    }

    /**
     * Helper to create a WritableMap, tolerating test environments where native
     * libraries aren't loaded.
     */
    private WritableMap safeCreateMap() {
        try {
            return Arguments.createMap();
        } catch (Throwable t) {
            return new com.facebook.react.bridge.JavaOnlyMap();
        }
    }

    /**
     * Helper to create a WritableArray, tolerating test environments where native
     * libraries aren't loaded.
     */
    private WritableArray safeCreateArray() {
        try {
            return Arguments.createArray();
        } catch (Throwable t) {
            return new com.facebook.react.bridge.JavaOnlyArray();
        }
    }

    /**
     * Construct a user info map for an error result.
     *
     * @param isNetworkError is true for a network, as opposed to general, error
     *                       type
     */
    private WritableMap getErrorUserInfo(boolean isNetworkError) {
        WritableMap userInfo = safeCreateMap();
        if (isNetworkError)
            userInfo.putString("type", "network");
        else
            userInfo.putString("type", "general");
        return userInfo;
    }

    /**
     * Construct a user info map for a rejection result.
     * 
     * @param rejectionARC     the ARC or empty string if not enabled
     * @param rejectionReasons the rejection reasons or empty string if not enabled
     */
    private WritableMap getRejectionUserInfo(String rejectionARC, String rejectionReasons) {
        WritableMap userInfo = safeCreateMap();
        userInfo.putString("type", "rejection");
        userInfo.putString("rejectionARC", rejectionARC);
        userInfo.putString("rejectionReasons", rejectionReasons);
        return userInfo;
    }

    /**
     * Initializes the ApproovService with an account configuration and comment.
     * Service-layer state is only reset after the platform SDK confirms success.
     * The platform SDK returns true on first initialization or false if it is
     * already initialized with the same configuration (treated as success). Any other
     * failure, such as a different-config conflict, throws and is surfaced as a
     * rejected promise.
     *
     * @param config  the configuration string, or empty string for bypass mode
     * @param comment optional comment forwarded to the native SDK, or null
     * @param promise resolved on success, rejected on failure
     */
    @ReactMethod
    public void initialize(String config, String comment, Promise promise) {
        if (config == null) {
            promise.reject("initialize", "config must not be null; pass \"\" for bypass mode",
                    getErrorUserInfo(false));
            return;
        }

        // If we are already initialized with a valid config, ignore any subsequent
        // empty config initialization
        if (isApproovEnabled() && config.isEmpty()) {
            log(LOG_INFO, TAG, "ApproovService already initialized with a valid config; ignoring empty configuration");
            promise.resolve(null);
            return;
        }

        // Initialize the platform SDK if not in bypass mode (empty config).
        // State is only modified after the SDK confirms success, preserving the current
        // operating mode (protected or bypass) if the call fails.
        try {
            if (!config.isEmpty()) {
                boolean sdkInitialized = Approov.initialize(applicationContext, config, "auto", comment);
                if (!sdkInitialized) {
                    log(LOG_DEBUG, TAG, "Approov SDK already initialized");
                }
            }
            // SDK succeeded (or bypass) — now commit a fresh service-layer state.
            // Same-config re-initialization is an initialization boundary too: it is
            // forwarded to the SDK first, then runtime configuration and custom
            // mutators are reset only after native success.
            // The reset and commit are performed under the instance monitor so the
            // transition is atomic relative to the interceptor, which reads isInitialized,
            // isApproovEnabled and the header/substitution/exclusion state through
            // synchronized getters on OkHttp network threads. Without this lock a request
            // racing a re-initialization could observe the transient isInitialized=false /
            // initialConfig=null window (these are non-volatile static fields written with
            // no happens-before guarantee), and forward a request that should be protected
            // without an Approov token. The platform SDK call above is intentionally left
            // outside the lock so its network work never blocks those getters. iOS performs
            // the equivalent reset inside @synchronized(initializerLock).
            // Build the pins for the new configuration before committing any state. If they
            // cannot be built, nothing is committed and the promise rejects: the service must
            // never report initialized while still holding the previous pins, or requests
            // would carry tokens over connections Approov does not pin.
            CertificatePinner pins = ApproovCertificatePinner.build(!config.isEmpty());
            synchronized (this) {
                // Warn about runtime configuration that is about to be discarded. Token
                // binding ceasing to apply is the security-relevant one, so it is called
                // out separately from the rest.
                if ((bindingHeader != null) && !bindingHeader.equals(launchBindingHeader))
                    log(LOG_WARN, TAG, "initialization is discarding the binding header - re-apply " +
                            "setBindingHeader after initialize or tokens will no longer be " +
                            "bound to that header value");
                if (!substitutionHeaders.isEmpty() || !substitutionQueryParams.isEmpty()
                        || !exclusionURLRegexs.isEmpty())
                    log(LOG_WARN, TAG, "initialization is discarding runtime configuration " +
                            "(substitution headers/query params and exclusion regexes) - " +
                            "re-apply it after initialize if it is still required");
                isInitialized = false;
                initialConfig = null;
                lastARC = "";
                useApproovStatusIfNoToken = false;
                // the defaults, or what approov.props set at launch
                approovTokenHeader = (launchTokenHeader != null) ? launchTokenHeader : APPROOV_TOKEN_HEADER;
                approovTraceIDHeader = APPROOV_TRACE_ID_HEADER;
                approovTokenPrefix = (launchTokenPrefix != null) ? launchTokenPrefix : APPROOV_TOKEN_PREFIX;
                bindingHeader = launchBindingHeader;
                substitutionHeaders = new HashMap<>();
                substitutionQueryParams = new HashMap<>();
                exclusionURLRegexs = new HashMap<>();
                suppressLoggingUnknownURL = false;
                sessionMetadataCollectionEnabled = true;
                if ((serviceMutator != null) && (serviceMutator != ApproovServiceMutator.DEFAULT))
                    log(LOG_WARN, TAG, "initialization is discarding a custom service mutator - re-apply " +
                            "setServiceMutatorType (or setServiceMutator) after initialize if a " +
                            "custom policy is still required");
                serviceMutator = buildDefaultServiceMutator();
                pinningInterceptor.installPins(pins);
                initialConfig = config;
                isInitialized = true;
            }
            notifyPinChangeListeners();
            if (isApproovEnabled()) {
                Approov.setUserProperty("approov-react-native");
                log(LOG_INFO, TAG, "initialized on deviceID " + Approov.getDeviceID());
            } else {
                log(LOG_INFO, TAG, "initialized without Approov SDK");
            }
            promise.resolve(null);
        } catch (IllegalArgumentException e) {
            log(LOG_ERROR, TAG, "initialization failed: " + e.getMessage());
            // Report initialization or pin-refresh failure; protected callers must not proceed.
            promise.reject("initialize", "initialize IllegalArgument: " + e.getMessage(), getErrorUserInfo(false));
        } catch (IllegalStateException e) {
            log(LOG_ERROR, TAG, "initialization failed: " + e.getMessage());
            // Report initialization or pin-refresh failure; protected callers must not proceed.
            promise.reject("initialize", "initialize IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Returns the Approov initialization status.
     * 
     * @return true if Approov is initialized, false otherwise
     */
    public synchronized boolean isInitialized() {
        return isInitialized;
    }

    /**
     * Returns the Approov service-layer initialization status to the React Native
     * bridge.
     *
     * @param promise React Native promise resolved with true if the service layer
     *                is
     *                initialized
     */
    @ReactMethod
    public void isInitialized(Promise promise) {
        promise.resolve(isInitialized());
    }

    /**
     * Returns true when the service layer is initialized and Approov-backed
     * request protection is active.
     */
    public synchronized boolean isApproovEnabled() {
        return isInitialized && initialConfig != null && !initialConfig.isEmpty();
    }

    /**
     * Returns true when the service layer is initialized and the native Approov SDK
     * is active.
     *
     * @param promise React Native promise resolved with true if Approov-backed
     *                protection is enabled
     */
    @ReactMethod
    public void isApproovEnabled(Promise promise) {
        promise.resolve(isApproovEnabled());
    }

    /**
     * Gets the Attestation Response Code (ARC) from the most recent token, secure string or custom
     * JWT fetch made by this layer, either by the interceptor or by a direct method. It performs no
     * fetch of its own, so it can be read after a rejected request to correlate with your backend
     * API. An empty string is resolved if no fetch has been made since initialization, if the last
     * fetch carried no ARC, or if ARC is not enabled for the account.
     *
     * @param promise React Native promise to resolve with ARC string or empty
     *                string
     */
    @ReactMethod
    public void getLastARC(Promise promise) {
        log(LOG_INFO, TAG, "ApproovService: getLastARC");
        promise.resolve(lastARC);
    }

    /**
     * Records the ARC of a fetch result as the most recent one. An empty or null ARC clears the
     * previous value, as the ARC belongs to the last fetch.
     *
     * @param approovResults is the fetch result, or null if the fetch failed without a result
     */
    static void recordLastARC(Approov.TokenFetchResult approovResults) {
        String arc = (approovResults != null) ? approovResults.getARC() : null;
        lastARC = (arc != null) ? arc : "";
    }

    /**
     * Sets an install attributes token to be sent to the server and associated with
     * this particular
     * app installation for future Approov token fetches. The token must be signed,
     * within its
     * expiry time and bound to the correct device ID for it to be accepted by the
     * server.
     * Calling this method ensures that the next call to fetch an Approov
     * token will not use a cached version, so that this information can be
     * transmitted to the server.
     *
     * @param attrs is the signed JWT holding the new install attributes
     */
    @ReactMethod
    public void setInstallAttrsInToken(String attrs, Promise promise) {
        if (!isApproovEnabled()) {
            log(LOG_ERROR, TAG, "setInstallAttrsInToken: Approov is not enabled");
            promise.reject("setInstallAttrsInToken", "Approov is not enabled", getErrorUserInfo(false));
            return;
        }
        try {
            Approov.setInstallAttrsInToken(attrs);
            log(LOG_DEBUG, TAG, "setInstallAttrsInToken");
            promise.resolve(null);
        } catch (IllegalArgumentException e) {
            log(LOG_ERROR, TAG, "setInstallAttrsInToken failed with IllegalArgument: " + e.getMessage());
            promise.reject("setInstallAttrsInToken", "IllegalArgument: " + e.getMessage(), getErrorUserInfo(false));
        } catch (IllegalStateException e) {
            log(LOG_ERROR, TAG, "setInstallAttrsInToken failed with IllegalState: " + e.getMessage());
            promise.reject("setInstallAttrsInToken", "IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Sets a flag indicating if the Approov fetch status should be used as the
     * token header value if the actual token fetch fails or returns an empty token.
     *
     * @param shouldUse is true if the status should be used as the token value
     */
    @ReactMethod
    public synchronized void setUseApproovStatusIfNoToken(boolean shouldUse) {
        log(LOG_DEBUG, TAG, "setUseApproovStatusIfNoToken " + shouldUse);
        setUseApproovStatusIfNoTokenInternal(shouldUse);
    }

    /**
     * Sets a development key indicating that the app is a development version and
     * it should
     * pass attestation even if the app is not registered or it is running on an
     * emulator. The
     * development key value can be rotated at any point in the account if a version
     * of the app
     * containing the development key is accidentally released. This is primarily
     * used for situations where the app package must be modified or resigned in
     * some way as part of the testing process.
     *
     * @param devKey  is the development key to be used
     * @param promise to be fulfilled once the development key has been set
     */
    @ReactMethod
    public void setDevKey(String devKey, Promise promise) {
        if (!isApproovEnabled()) {
            log(LOG_ERROR, TAG, "setDevKey: Approov is not enabled");
            promise.reject("setDevKey", "Approov is not enabled", getErrorUserInfo(false));
            return;
        }
        try {
            Approov.setDevKey(devKey);
            log(LOG_INFO, TAG, "setDevKey");
            promise.resolve(null);
        } catch (IllegalStateException e) {
            promise.reject("setDevKey", "IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        } catch (IllegalArgumentException e) {
            promise.reject("setDevKey", "IllegalArgument: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Indicates that logging for unknown (and excluded) URLs should be suppressed.
     * This prevents excessive
     * logging for fetches not associated with Approov protection.
     */
    @ReactMethod
    public synchronized void setSuppressLoggingUnknownURL() {
        log(LOG_DEBUG, TAG, "setSuppressLoggingUnknownURL");
        suppressLoggingUnknownURL = true;
    }

    /**
     * iOS-specific delegate allow-list API.
     * No-op on Android to keep the JS API surface cross-platform safe.
     *
     * @param delegatePattern the delegate class name pattern
     */
    @ReactMethod
    public void addAllowedDelegate(String delegatePattern) {
        log(LOG_DEBUG, TAG, "addAllowedDelegate: no-op on Android (" + delegatePattern + ")");
    }

    /**
     * Enables or disables extended session metadata collection.
     * No-op on Android today, but retained for JS API parity.
     *
     * @param enabled true to enable metadata collection, false to disable it
     */
    @ReactMethod
    public synchronized void setSessionMetadataCollectionEnabled(boolean enabled) {
        log(LOG_DEBUG, TAG, "setSessionMetadataCollectionEnabled: no-op on Android (" + enabled + ")");
        sessionMetadataCollectionEnabled = enabled;
    }

    /**
     * Returns whether extended session metadata collection is enabled.
     *
     * @param promise resolves to the current flag value
     */
    @ReactMethod
    public synchronized void getSessionMetadataCollectionEnabled(Promise promise) {
        promise.resolve(sessionMetadataCollectionEnabled);
    }

    /**
     * Retrieves session diagnostics functionality for React Native cross-platform
     * parity.
     * Note: Android does not retain an equivalent granular session ledger today.
     *
     * @param promise resolves to the session diagnostics
     */
    @ReactMethod
    public void getSessionDiagnostics(Promise promise) {
        WritableMap diagnostics = safeCreateMap();
        diagnostics.putBoolean("enabled", sessionMetadataCollectionEnabled);
        diagnostics.putString("message", "Android does not retain an extended session ledger.");
        promise.resolve(diagnostics);
    }

    /**
     * Reads the debuggable flag of the host app. This reflects the app's build type, not this
     * library's, so it is true for a React Native debug build and false for a release build.
     *
     * @param context the context of the host app, which may be null in tests
     * @return true if the app is debuggable
     */
    private static boolean isDebuggable(Context context) {
        if (context == null)
            return false;
        ApplicationInfo info = context.getApplicationInfo();
        return (info != null) && ((info.flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0);
    }

    /**
     * Gets whether the host app is debuggable. The interceptor only forwards local development
     * hosts, such as the Android emulator alias for the development machine, when this is true.
     *
     * @return true if the host app is debuggable
     */
    boolean isAppDebuggable() {
        return appDebuggable;
    }

    /**
     * Determines if requests should proceed on a network fail or not.
     * 
     * @return true if logging should be suppressed for unknown (and excluded) URLs.
     */
    public synchronized boolean isSuppressLoggingUnknownURL() {
        return suppressLoggingUnknownURL;
    }

    /**
     * Sets the header that the Approov token is added on, as well as an optional
     * prefix String (such as "Bearer "). By default the token is provided on
     * "Approov-Token" with no prefix.
     *
     * @param header is the header to place the Approov token on
     * @param prefix is any prefix String for the Approov token header
     */
    @ReactMethod
    public synchronized void setTokenHeader(String header, String prefix) {
        // a request must never go out without its token, so a header name that is null or empty is
        // refused and the current one is kept
        if ((header == null) || header.isEmpty()) {
            log(LOG_WARN, TAG, "setTokenHeader ignored: the header name is empty, the token header stays "
                    + approovTokenHeader);
            return;
        }
        log(LOG_DEBUG, TAG, "setTokenHeader " + header + ", " + prefix);
        approovTokenHeader = header;
        approovTokenPrefix = (prefix == null) ? APPROOV_TOKEN_PREFIX : prefix;
    }

    /**
     * Provides the Approov token header.
     * 
     * @return String token header
     */
    public synchronized String getTokenHeader() {
        return approovTokenHeader;
    }

    /**
     * Sets the header name that is used to pass any optional Approov TraceID debug
     * value. By default the TraceID is provided on "Approov-TraceID" if one is
     * available. Passing null disables adding the TraceID header.
     *
     * @param header is the name of the header on which to place the Approov
     *               TraceID, or null to disable the header
     */
    @ReactMethod
    public synchronized void setTraceIDHeader(String header) {
        log(LOG_DEBUG, TAG, "setTraceIDHeader " + header);
        approovTraceIDHeader = header;
    }

    /**
     * Provides the Approov TraceID header.
     * 
     * @param promise React Native promise to resolve with the TraceID header
     */
    @ReactMethod
    public void getTraceIDHeader(Promise promise) {
        promise.resolve(getTraceIDHeader());
    }

    /**
     * Gets the name of the header that is used to hold the optional Approov
     * TraceID.
     *
     * @return String the name of the header used for the Approov TraceID, or
     *         null if disabled
     */
    public synchronized String getTraceIDHeader() {
        return approovTraceIDHeader;
    }

    /**
     * Provides any specified Approov token prefix.
     * 
     * @return String token prefix
     */
    public synchronized String getTokenPrefix() {
        return approovTokenPrefix;
    }

    /**
     * Sets a binding header that may be present on requests being made. A header
     * should be
     * chosen whose value is unchanging for most requests (such as an Authorization
     * header).
     * If the header is present, then a hash of the header value is included in the
     * issued Approov
     * tokens to bind them to the value. This may then be verified by the backend
     * API integration.
     *
     * @param header is the header to use for Approov token binding
     */
    @ReactMethod
    public synchronized void setBindingHeader(String header) {
        log(LOG_DEBUG, TAG, "setBindingHeader " + header);
        bindingHeader = header;
    }

    /**
     * Provides any specified binding header.
     * 
     * @return String binding header or null if not set
     */
    public synchronized String getBindingHeader() {
        return bindingHeader;
    }

    /**
     * Adds the name of a header which should be subject to secure strings
     * substitution. This
     * means that if the header is present then the value will be used as a key to
     * look up a
     * secure string value which will be substituted into the header value instead.
     * This allows
     * easy migration to the use of secure strings. A required prefix may be
     * specified to deal
     * with cases such as the use of "Bearer " prefixed before values in an
     * authorization header.
     *
     * @param header         is the header to be marked for substitution
     * @param requiredPrefix is any required prefix to the value being substituted
     */
    @ReactMethod
    public synchronized void addSubstitutionHeader(String header, String requiredPrefix) {
        log(LOG_DEBUG, TAG, "addSubstitutionHeader " + header + ", " + requiredPrefix);
        substitutionHeaders.put(header, requiredPrefix);
    }

    /**
     * Removes a header previously added using addSubstitutionHeader.
     *
     * @param header is the header to be removed for substitution
     */
    @ReactMethod
    public synchronized void removeSubstitutionHeader(String header) {
        log(LOG_DEBUG, TAG, "removeSubstitutionHeader " + header);
        substitutionHeaders.remove(header);
    }

    /**
     * Gets all of the substitution headers that are currently setup in a new map.
     * 
     * @return Map<String, String> of the substitution headers mapped to their
     *         required prefix
     */
    public synchronized Map<String, String> getSubstitutionHeaders() {
        return new HashMap<>(substitutionHeaders);
    }

    /**
     * Adds a key name for a query parameter that should be subject to secure
     * strings substitution.
     * This means that if the query parameter is present in a URL then the value
     * will be used as a
     * key to look up a secure string value which will be substituted as the query
     * parameter value
     * instead. This allows easy migration to the use of secure strings.
     *
     * @param key is the query parameter key name to be added for substitution
     */
    @ReactMethod
    public synchronized void addSubstitutionQueryParam(String key) {
        try {
            Pattern pattern = substitutionQueryPattern(key);
            substitutionQueryParams.put(key, pattern);
            log(LOG_DEBUG, TAG, "addSubstitutionQueryParam " + key);
        } catch (PatternSyntaxException e) {
            log(LOG_ERROR, TAG, "addSubstitutionQueryParam " + key + " error: " + e.getMessage());
        }
    }

    /**
     * Builds the pattern that finds a substitution query parameter and its value in a URL. The key is
     * matched as a literal string, so that a key such as "a.b" never matches another parameter.
     *
     * @param key is the query parameter key name
     * @return the pattern, whose group 1 is the value
     */
    static Pattern substitutionQueryPattern(String key) {
        return Pattern.compile("[\\?&]" + Pattern.quote(key) + "=([^&;]+)");
    }

    /**
     * Determines if a header can carry a value unchanged: only tab and printable ASCII.
     * OkHttp refuses any other character with an exception that quotes the value.
     *
     * @param value is the value
     * @return true if a header carries the value unchanged
     */
    static boolean isSafeHeaderValue(String value) {
        if (value == null)
            return true;
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            if ((c != '\t') && ((c < 0x20) || (c > 0x7e)))
                return false;
        }
        return true;
    }

    /**
     * Determines if a header carries a whole value unchanged: only tab and printable ASCII, and no
     * space or tab at either end, which OkHttp trims and a receiver strips (RFC 9110 section 5.5).
     *
     * @param value is the whole header value, after any required prefix
     * @return true if a header carries the value unchanged
     */
    static boolean isCarriedInHeader(String value) {
        if (!isSafeHeaderValue(value))
            return false;
        if (value.isEmpty())
            return true;
        char first = value.charAt(0);
        char last = value.charAt(value.length() - 1);
        return (first != ' ') && (first != '\t') && (last != ' ') && (last != '\t');
    }

    /**
     * Determines if a URL carries a secure string unchanged in the given occurrence of a query
     * parameter, reading it back from the query as OkHttp stores it. A value OkHttp drops
     * characters from, or one that changes the structure of the URL, such as one holding "&" or "#",
     * is not carried unchanged.
     *
     * @param url is the URL with the secure string substituted
     * @param pattern is the pattern of the query parameter
     * @param occurrence is the index of the occurrence of the parameter that was substituted
     * @param secureString is the secure string
     * @return true if the URL carries the secure string as it is or percent-encoded
     */
    static boolean isCarriedInQuery(String url, Pattern pattern, int occurrence, String secureString) {
        HttpUrl parsed = HttpUrl.parse(url);
        if ((parsed == null) || (parsed.encodedQuery() == null))
            return false;
        Matcher stored = pattern.matcher("?" + parsed.encodedQuery());
        String value = null;
        for (int i = 0; i <= occurrence; i++) {
            if (!stored.find())
                return false;
            value = stored.group(1);
        }
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            if ((c < 0x20) || (c > 0x7e))
                return false;
        }
        return value.equals(secureString) || secureString.equals(percentDecode(value));
    }

    // decodes a percent-encoded UTF-8 value, or returns null if it is not validly encoded
    private static String percentDecode(String value) {
        java.io.ByteArrayOutputStream bytes = new java.io.ByteArrayOutputStream();
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            if (c == '%') {
                if (i + 2 >= value.length())
                    return null;
                int high = Character.digit(value.charAt(i + 1), 16);
                int low = Character.digit(value.charAt(i + 2), 16);
                if ((high < 0) || (low < 0))
                    return null;
                bytes.write((high << 4) | low);
                i += 2;
            } else {
                byte[] encoded = String.valueOf(c).getBytes(java.nio.charset.StandardCharsets.UTF_8);
                bytes.write(encoded, 0, encoded.length);
            }
        }
        return new String(bytes.toByteArray(), java.nio.charset.StandardCharsets.UTF_8);
    }

    /**
     * Removes a query parameter key name previously added using
     * addSubstitutionQueryParam.
     *
     * @param key is the query parameter key name to be removed for substitution
     */
    @ReactMethod
    public synchronized void removeSubstitutionQueryParam(String key) {
        log(LOG_DEBUG, TAG, "removeSubstitutionQueryParam " + key);
        substitutionQueryParams.remove(key);
    }

    /**
     * Gets all of the substitution query parameters that are currently setup in a
     * new map.
     * 
     * @return Map<String, Pattern> of the substitution query parameters mapped to
     *         their regex patterns
     */
    public synchronized Map<String, Pattern> getSubstitutionQueryParams() {
        return new HashMap<>(substitutionQueryParams);
    }

    /**
     * Adds an exclusion URL regular expression. If a URL for a request matches this
     * regular expression then it will bypass Approov request mutation, such as
     * token injection, trace headers, message signing and secure string
     * substitution. If the URL belongs to a host that is protected by Approov then
     * the connection is still subject to Approov pinning. Note that this facility
     * must be used with
     * EXTREME CAUTION due to the impact of dynamic pinning. Pinning may be applied
     * to all domains added
     * using Approov, and updates to the pins are received when an Approov fetch is
     * performed. If you
     * exclude some URLs on domains that are protected with Approov, then these will
     * be protected with
     * Approov pins but without a path to update the pins until a URL is used that
     * is not excluded. Thus
     * you are responsible for ensuring that there is always a possibility of
     * calling a non-excluded
     * URL, or you should make an explicit call to fetchToken if there are
     * persistent pinning failures.
     * Conversely, use of those option may allow a connection to be established
     * before any dynamic pins
     * have been received via Approov, thus potentially opening the channel to a
     * MitM.
     *
     * @param urlRegex is the regular expression that will be compared against URLs
     *                 to exlude them
     */
    @ReactMethod
    public synchronized void addExclusionURLRegex(String urlRegex) {
        try {
            Pattern pattern = Pattern.compile(urlRegex);
            exclusionURLRegexs.put(urlRegex, pattern);
            log(LOG_DEBUG, TAG, "addExclusionURLRegex " + urlRegex);
        } catch (PatternSyntaxException e) {
            log(LOG_ERROR, TAG, "addExclusionURLRegex " + urlRegex + " error: " + e.getMessage());
        }
    }

    /**
     * Removes an exclusion URL regular expression previously added using
     * addExclusionURLRegex.
     *
     * @param urlRegex is the regular expression that will be compared against URLs
     *                 to exlude them
     */
    @ReactMethod
    public synchronized void removeExclusionURLRegex(String urlRegex) {
        log(LOG_DEBUG, TAG, "removeExclusionURLRegex " + urlRegex);
        exclusionURLRegexs.remove(urlRegex);
    }

    /**
     * Gets all of the exclusion URL regexs that are currently setup in a new map.
     * 
     * @return Map<String, Pattern> of the exclusion URL regexs mapped to their
     *         regex patterns
     */
    public synchronized Map<String, Pattern> getExclusionURLRegexs() {
        return new HashMap<>(exclusionURLRegexs);
    }

    /**
     * Gets the signature for the given message. This uses an account specific
     * message signing key.
     *
     * @param message is the message whose content is to be signed
     * @return String of the base64 encoded message signature
     * @throws ApproovException if there was a problem
     */
    public static String getAccountMessageSignature(String message) throws ApproovException {
        if (!isInitialized || initialConfig == null || initialConfig.isEmpty()) {
            throw new ApproovException("getAccountMessageSignature: Approov is not enabled");
        }
        try {
            String signature = Approov.getMessageSignature(message);
            if (signature == null)
                throw new ApproovException("no account signature available");
            return signature;
        } catch (IllegalStateException e) {
            throw new ApproovException(e);
        } catch (IllegalArgumentException e) {
            throw new ApproovException(e);
        }
    }

    /**
     * Gets the install signature for the given message. This uses an app install
     * specific message signing key.
     *
     * @param message is the message whose content is to be signed
     * @return String of the base64 encoded message signature in ASN.1 DER format
     * @throws ApproovException if there was a problem
     */
    public static String getInstallMessageSignature(String message) throws ApproovException {
        if (!isInitialized || initialConfig == null || initialConfig.isEmpty()) {
            throw new ApproovException("getInstallMessageSignature: Approov is not enabled");
        }
        try {
            String signature = Approov.getInstallMessageSignature(message);
            if (signature == null)
                throw new ApproovException("no install signature available");
            return signature;
        } catch (IllegalStateException e) {
            throw new ApproovException(e);
        } catch (IllegalArgumentException e) {
            throw new ApproovException(e);
        }
    }

    // set once the use of the device clock for a signature time has been reported
    private static final AtomicBoolean signatureClockFallbackReported = new AtomicBoolean(false);

    // clears the once per process flag of the device clock report
    static void resetSignatureClockFallbackForTesting() {
        signatureClockFallbackReported.set(false);
    }

    /**
     * Gets the time for the created and expires message signature parameters. This is the server adjusted
     * time from the Approov SDK, so that it agrees with the clock of your backend API, when Approov is
     * enabled and the SDK provides it. Otherwise it is the device clock.
     *
     * @return the signature time in milliseconds since the epoch
     */
    static long signatureTimeMillis() {
        long serverTime = 0;
        if (isInitialized && (initialConfig != null) && !initialConfig.isEmpty()) {
            try {
                serverTime = Approov.getServerAdjustedCurrentTimeMS();
            } catch (RuntimeException | LinkageError e) {
                // the device clock is used below
                serverTime = 0;
            }
        }
        if (serverTime > 0)
            return serverTime;
        if (signatureClockFallbackReported.compareAndSet(false, true))
            log(LOG_WARN, TAG, "Message signing: server adjusted time is not available. The device clock is used.");
        return System.currentTimeMillis();
    }

    /**
     * Gets the current time adjusted to the clock of the Approov servers. Use it to set times that your
     * backend API checks, as the device clock can be wrong.
     *
     * @param promise to be fulfilled with the time in milliseconds since the epoch, or rejected if
     *                Approov is not initialized or not enabled
     */
    @ReactMethod
    public void getServerAdjustedCurrentTimeMS(Promise promise) {
        if (!isInitialized()) {
            promise.reject("getServerAdjustedCurrentTimeMS", "Approov is not initialized", getErrorUserInfo(false));
            return;
        }
        if (!isApproovEnabled()) {
            promise.reject("getServerAdjustedCurrentTimeMS", "Approov is disabled", getErrorUserInfo(false));
            return;
        }
        try {
            long time = Approov.getServerAdjustedCurrentTimeMS();
            if (time <= 0)
                time = System.currentTimeMillis();
            promise.resolve((double) time);
        } catch (IllegalStateException e) {
            promise.reject("getServerAdjustedCurrentTimeMS", "IllegalState: " + e.getMessage(),
                    getErrorUserInfo(false));
        } catch (RuntimeException | LinkageError e) {
            // a React method that throws ends the app, so any other SDK failure rejects the promise
            promise.reject("getServerAdjustedCurrentTimeMS", e.getClass().getName() + ": " + e.getMessage(),
                    getErrorUserInfo(false));
        }
    }

    /**
     * Does nothing. precheck is obsolete and will be removed in a future major version. It makes no Approov fetch, logs a
     * warning, and resolves the promise.
     *
     * @param promise is resolved at once
     * @deprecated precheck is obsolete and will be removed in a future major version
     */
    @Deprecated
    @ReactMethod
    public void precheck(Promise promise) {
        log(LOG_WARN, TAG, "precheck is obsolete. It does nothing and will be removed in a future major version");
        promise.resolve(null);
    }

    /**
     * Gets the device ID used by Approov to identify the particular device that the
     * SDK is running on. Note
     * that different Approov apps on the same device will return a different ID.
     * Moreover, the ID may be
     * changed by an uninstall and reinstall of the app.
     * 
     * @param promise to be fulfilled with the device ID
     */
    @ReactMethod
    public void getDeviceID(Promise promise) {
        try {
            String deviceID = Approov.getDeviceID();
            log(LOG_DEBUG, TAG, "getDeviceID: " + deviceID);
            promise.resolve(deviceID);
        } catch (IllegalStateException e) {
            promise.reject("getDeviceID", "IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Directly sets the data hash to be included in subsequently fetched Approov
     * tokens. If the hash is
     * different from any previously set value then this will cause the next token
     * fetch operation to
     * fetch a new token with the correct payload data hash. The hash appears in the
     * 'pay' claim of the Approov token as a base64 encoded string of the SHA256
     * hash of the
     * data. Note that the data is hashed locally and never sent to the Approov
     * cloud service.
     * 
     * @param data    is the data to be hashed and set in the token
     * @param promise to be fulfilled once the data hash has been changed
     */
    @ReactMethod
    public void setDataHashInToken(String data, Promise promise) {
        if (!isInitialized) {
            promise.reject("approov_error", "Approov is not initialized", getErrorUserInfo(false));
            return;
        }
        if (!isApproovEnabled()) {
            promise.reject("approov_error", "Approov is disabled", getErrorUserInfo(false));
            return;
        }
        if (data == null) {
            promise.reject("setDataHashInToken", "IllegalArgument: data must not be null", getErrorUserInfo(false));
            return;
        }
        try {
            Approov.setDataHashInToken(data);
            log(LOG_DEBUG, TAG, "setDataHashInToken");
            promise.resolve(null);
        } catch (IllegalStateException e) {
            promise.reject("setDataHashInToken", "IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        } catch (IllegalArgumentException e) {
            promise.reject("setDataHashInToken", "IllegalArgument: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Performs an Approov token fetch for the given URL. This should be used in
     * situations where it
     * is not possible to use the networking interception to add the token. This
     * will
     * likely require network access so may take some time to complete. The promise
     * will be
     * rejected if there is some problem. The promise rejection userInfo.type will
     * be "network" for
     * networking issues where a user initiated retry of the operation should be
     * allowed.
     * 
     * @param url     is the URL giving the domain for the token fetch
     * @param promise to be fulfilled with the result of the fetch
     */
    @ReactMethod
    public void fetchToken(String url, Promise promise) {
        if (!isInitialized) {
            promise.reject("approov_error", "Approov is not initialized", getErrorUserInfo(false));
            return;
        }
        if (!isApproovEnabled()) {
            promise.reject("approov_error", "Approov is disabled", getErrorUserInfo(false));
            return;
        }
        try {
            Approov.fetchApproovToken(new FetchTokenHandler(promise), url);
        } catch (IllegalStateException e) {
            promise.reject("fetchToken", "IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        } catch (IllegalArgumentException e) {
            promise.reject("fetchToken", "IllegalArgument: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Callback handler for fetching a token that fulfills the provided promise.
     */
    final class FetchTokenHandler implements Approov.TokenFetchCallback {
        // promise to be fulflled by the handler
        private Promise promise;

        /**
         * Construct a new FetchTokenHandler.
         * 
         * @param promise is the Promise to be fulfilled by the handler
         */
        public FetchTokenHandler(Promise promise) {
            this.promise = promise;
        }

        @Override
        public void approovCallback(Approov.TokenFetchResult result) {
            recordLastARC(result);
            log(LOG_INFO, TAG, "fetchToken: " + result.getStatus().toString());
            if ((result.getStatus() == Approov.TokenFetchStatus.NO_NETWORK) ||
                    (result.getStatus() == Approov.TokenFetchStatus.POOR_NETWORK) ||
                    (result.getStatus() == Approov.TokenFetchStatus.MITM_DETECTED))
                // we are unable to get the token due to network conditions
                promise.reject("fetchToken", "fetchToken: " + result.getStatus().toString(), getErrorUserInfo(true));
            else if (result.getStatus() != Approov.TokenFetchStatus.SUCCESS)
                // we are unable to get the token due to a more permanent error
                promise.reject("fetchToken", "fetchToken: " + result.getStatus().toString(), getErrorUserInfo(false));
            else
                // provide the Approov token result
                promise.resolve(result.getToken());
        }
    }

    /**
     * Gets the signature for the given message. This uses an account specific
     * message signing key that is
     * transmitted to the SDK after a successful fetch if the facility is enabled
     * for the account. Note
     * that if the attestation failed then the signing key provided is actually
     * random so that the
     * signature will be incorrect. An Approov token should always be included in
     * the message
     * being signed and sent alongside this signature to prevent replay attacks.
     *
     * @param message is the message whose content is to be signed
     * @param promise to be fulfilled with the signature
     */
    @ReactMethod
    public void getAccountMessageSignature(String message, Promise promise) {
        resolveAccountSignature("getAccountMessageSignature", message, promise);
    }

    // resolves the account signature of a message, naming the method that was called in a rejection and log
    private void resolveAccountSignature(String method, String message, Promise promise) {
        if (!isApproovEnabled()) {
            log(LOG_ERROR, TAG, method + ": Approov is not enabled");
            promise.reject(method, "Approov is not enabled", getErrorUserInfo(false));
            return;
        }
        try {
            String signature = Approov.getMessageSignature(message);
            log(LOG_DEBUG, TAG, method);
            if (signature == null)
                promise.reject(method, "no signature available", getErrorUserInfo(false));
            else
                promise.resolve(signature);
        } catch (IllegalStateException e) {
            promise.reject(method, "IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        } catch (IllegalArgumentException e) {
            promise.reject(method, "IllegalArgument: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    // true once the deprecation warning of getMessageSignature has been logged
    private static final AtomicBoolean messageSignatureDeprecationLogged =
            new AtomicBoolean();

    /**
     * Gets the account signature for the given message, as getAccountMessageSignature does. The first call in
     * the process logs a deprecation warning.
     *
     * @param message is the message whose content is to be signed
     * @param promise to be fulfilled with the signature
     * @deprecated use getAccountMessageSignature
     */
    @Deprecated
    @ReactMethod
    public void getMessageSignature(String message, Promise promise) {
        if (messageSignatureDeprecationLogged.compareAndSet(false, true))
            log(LOG_WARN, TAG, "getMessageSignature is deprecated: use getAccountMessageSignature");
        resolveAccountSignature("getMessageSignature", message, promise);
    }

    /**
     * Fetches a secure string with the given key. If newDef is not null then a
     * secure string for the particular app instance may be defined. In this case
     * the
     * new value is returned as the secure string. Use of an empty string for newDef
     * removes
     * the string entry. The promise will be rejected if there is some problem. The
     * promise
     * rejection userInfo.type will be "network" for networking issues where a user
     * initiated
     * retry of the operation should be allowed. If the attestation is rejected then
     * the type
     * will be "rejected" and then userInfo.rejectionARC and
     * userInfo.rejectionReasons may provide
     * additional information about the Approov rejection. Note that the returned
     * string
     * should NEVER be cached by your app, you should call this function when it is
     * needed.
     *
     * @param key     is the secure string key to be looked up
     * @param newDef  is any new definition for the secure string, or null for
     *                lookup only
     * @param promise to be fulfilled with the secure string (should not be cached
     *                by your app)
     */
    @ReactMethod
    public void fetchSecureString(String key, String newDef, Promise promise) {
        if (!isInitialized) {
            promise.reject("approov_error", "Approov is not initialized", getErrorUserInfo(false));
            return;
        }
        if (!isApproovEnabled()) {
            promise.reject("approov_error", "Approov is disabled", getErrorUserInfo(false));
            return;
        }
        // determine the type of operation as the values themselves cannot be logged
        String type = "lookup";
        if (newDef != null)
            type = "definition";

        // The Android SDK treats null/empty/overlong keys as local argument
        // failures rather than attester-driven BAD_KEY / UNKNOWN_KEY results.
        if (key == null) {
            promise.reject("fetchSecureString", "IllegalArgument: secure string key is null", getErrorUserInfo(false));
            return;
        }
        if (key.isEmpty() || key.length() > 64) {
            promise.reject("fetchSecureString", "IllegalArgument: secure string key is empty or too long",
                    getErrorUserInfo(false));
            return;
        }

        // fetch any secure string keyed by the value, catching any exceptions the SDK
        // might throw
        try {
            Approov.fetchSecureString(new FetchSecureStringHandler(promise, type, key), key, newDef);
        } catch (IllegalStateException e) {
            promise.reject("fetchSecureString", "IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        } catch (IllegalArgumentException e) {
            promise.reject("fetchSecureString", "IllegalArgument: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Callback handler for fetching a secure string that fulfills the provided
     * promise.
     */
    final class FetchSecureStringHandler implements Approov.TokenFetchCallback {
        // promise to be fulflled by the handler
        private Promise promise;

        // type of the secure string operation
        private String type;

        // secure string key being looked up
        private String key;

        /**
         * Construct a new FetchSecureStringHandler.
         * 
         * @param promise is the Promise to be fulfilled by the handler
         * @param type    is the type of secure string operation
         * @param key     is the secure string key being processed
         */
        public FetchSecureStringHandler(Promise promise, String type, String key) {
            this.promise = promise;
            this.type = type;
            this.key = key;
        }

        @Override
        public void approovCallback(Approov.TokenFetchResult result) {
            recordLastARC(result);
            log(LOG_INFO, TAG, "fetchSecureString " + type + " for " + key + ": " + result.getStatus().toString());
            if (result.getStatus() == Approov.TokenFetchStatus.REJECTED)
                // the secure string fetch has been rejected
                promise.reject("precheck",
                        "fetchSecureString: REJECTED " + result.getARC() + " " + result.getRejectionReasons(),
                        getRejectionUserInfo(result.getARC(), result.getRejectionReasons()));
            else if ((result.getStatus() == Approov.TokenFetchStatus.NO_NETWORK) ||
                    (result.getStatus() == Approov.TokenFetchStatus.POOR_NETWORK) ||
                    (result.getStatus() == Approov.TokenFetchStatus.MITM_DETECTED))
                // we are unable to get the secure string due to network conditions
                promise.reject("fetchSecureString", "fetchSecureString: " + result.getStatus().toString(),
                        getErrorUserInfo(true));
            else if ((result.getStatus() != Approov.TokenFetchStatus.SUCCESS) &&
                    (result.getStatus() != Approov.TokenFetchStatus.UNKNOWN_KEY))
                // we are unable to get the secure string due to a more permanent error
                promise.reject("fetchSecureString", "fetchSecureString: " + result.getStatus().toString(),
                        getErrorUserInfo(false));
            else
                // provide the secure string result
                promise.resolve(result.getSecureString());
        }
    }

    /**
     * Fetches a custom JWT with the given payload. The promise will be rejected if
     * there is
     * some problem. The promise rejection userInfo.type will be "network" for
     * networking
     * issues where a user initiated retry of the operation should be allowed. If
     * the
     * attestation is rejected then the type will be "rejected" and then
     * userInfo.rejectionARC and
     * userInfo.rejectionReasons may provide additional information about the
     * Approov rejection.
     *
     * @param payload is the marshaled JSON object for the claims to be included
     * @param promise to be fulfilled with the custom JWT (should not be cached by
     *                your app)
     */
    @ReactMethod
    public void fetchCustomJWT(String payload, Promise promise) {
        if (!isInitialized) {
            promise.reject("approov_error", "Approov is not initialized", getErrorUserInfo(false));
            return;
        }
        if (!isApproovEnabled()) {
            promise.reject("approov_error", "Approov is disabled", getErrorUserInfo(false));
            return;
        }
        try {
            new org.json.JSONObject(payload);
        } catch (org.json.JSONException e) {
            promise.reject("fetchCustomJWT", "IllegalArgument: Malformed JSON payload", getErrorUserInfo(false));
            return;
        }

        try {
            Approov.fetchCustomJWT(new FetchCustomJWTHandler(promise), payload);
        } catch (IllegalStateException e) {
            promise.reject("fetchCustomJWT", "IllegalState: " + e.getMessage(), getErrorUserInfo(false));
        } catch (IllegalArgumentException e) {
            promise.reject("fetchCustomJWT", "IllegalArgument: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Callback handler for fetching a custom JWT that fulfills the provided
     * promise.
     */
    final class FetchCustomJWTHandler implements Approov.TokenFetchCallback {
        // promise to be fulflled by the handler
        private Promise promise;

        /**
         * Construct a new FetchCustomJWTHandler.
         * 
         * @param promise is the Promise to be fulfilled by the handler
         */
        public FetchCustomJWTHandler(Promise promise) {
            this.promise = promise;
        }

        @Override
        public void approovCallback(Approov.TokenFetchResult result) {
            recordLastARC(result);
            log(LOG_INFO, TAG, "fetchCustomJWT: " + result.getStatus().toString());
            if (result.getStatus() == Approov.TokenFetchStatus.REJECTED)
                // the custom JWT fetch has been rejected
                promise.reject("precheck",
                        "fetchCustomJWT: REJECTED " + result.getARC() + " " + result.getRejectionReasons(),
                        getRejectionUserInfo(result.getARC(), result.getRejectionReasons()));
            else if ((result.getStatus() == Approov.TokenFetchStatus.NO_NETWORK) ||
                    (result.getStatus() == Approov.TokenFetchStatus.POOR_NETWORK) ||
                    (result.getStatus() == Approov.TokenFetchStatus.MITM_DETECTED))
                // we are unable to get the custom JWT due to network conditions
                promise.reject("fetchCustomJWT", "fetchCustomJWT: " + result.getStatus().toString(),
                        getErrorUserInfo(true));
            else if (result.getStatus() != Approov.TokenFetchStatus.SUCCESS)
                // we are unable to get the custom JWT due to a more permanent error
                promise.reject("fetchCustomJWT", "fetchCustomJWT: " + result.getStatus().toString(),
                        getErrorUserInfo(false));
            else
                // provide the custom JWT result
                promise.resolve(result.getToken());
        }
    }

    /**
     * Gets pinning diagnostics showing if the Approov interceptor and certificate
     * pinner are present.
     * 
     * @param promise to be fulfilled with the diagnostics map
     */
    @ReactMethod
    public void getPinningDiagnostics(Promise promise) {
        try {
            // the effective per-request builder (see effectiveRequestBuilder), never built
            OkHttpClient.Builder builder = effectiveRequestBuilder();
            WritableMap diagnostics = safeCreateMap();
            WritableArray interceptors = safeCreateArray();
            for (Interceptor interceptor : builder.interceptors())
                interceptors.pushString(interceptor.getClass().getName());
            for (Interceptor interceptor : builder.networkInterceptors())
                interceptors.pushString(interceptor.getClass().getName());
            diagnostics.putBoolean("isInterceptorPresent", hasApproovInterceptor(builder));
            diagnostics.putArray("interceptors", interceptors);

            // Only a network pinning interceptor enforces Approov pins. An empty pinner or
            // one accidentally placed in the application chain must not report protection.
            boolean isPinnerPresent = false;
            for (Interceptor interceptor : builder.networkInterceptors()) {
                if (interceptor instanceof ApproovPinningInterceptor &&
                        !((ApproovPinningInterceptor) interceptor).getCertificatePinner().getPins().isEmpty()) {
                    isPinnerPresent = true;
                    break;
                }
            }
            diagnostics.putBoolean("isPinnerPresent", isPinnerPresent);

            log(LOG_INFO, TAG, "getPinningDiagnostics: " + diagnostics.toString());
            promise.resolve(diagnostics);
        } catch (Exception e) {
            promise.reject("getPinningDiagnostics", "Exception: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Updates the OkHttpClient factory to ensure Approov is being used. This checks
     * if the current
     * OkHttpClient is already using Approov and if not then it creates a new
     * OkHttpClient that
     * includes the Approov protection and sets this as the default shared client.
     * This is useful
     * if the OkHttpClient has been overwritten by another library (such as a 3rd
     * party SDK).
     * 
     * @param wrapExisting is true if the existing OkHttpClient should be wrapped,
     *                     false to start fresh
     * @param promise      to be fulfilled with the result
     */
    @ReactMethod
    public void updateClientFactory(boolean wrapExisting, Promise promise) {
        try {
            // we obtain the NetworkingModule and the current client it is using
            NetworkingModule networkingModule = getReactApplicationContext().getNativeModule(NetworkingModule.class);
            // recover from the client the NetworkingModule is ACTUALLY using, not the provider's
            // cached singleton: copying the cache and then installing the copy on the module
            // would silently drop any interceptor another SDK had added to the live client
            OkHttpClient currentClient = getNetworkingModuleClient();
            if (currentClient == null)
                currentClient = OkHttpClientProvider.getOkHttpClient();

            // Another SDK may have replaced the factory after React Native built its live
            // client, which is the case this recovery is documented for. The live client
            // cannot contain that factory's settings, so build from the factory, as the next
            // context recreation would, keeping React Native's cookie bridge from the live
            // client. When the installed factory is our own, fall through and copy the live
            // client, which already carries anything registered before Approov.
            OkHttpClientFactory installedFactory = wrapExisting ? readInstalledOkHttpClientFactory() : null;
            if ((installedFactory != null) && !(installedFactory instanceof ApproovOwnedFactory)) {
                ApproovOkHttpClientFactory factory = new ApproovOkHttpClientFactory(installedFactory,
                        new ApproovClientBuilder(this, null));
                OkHttpClient newClient = factory.createNewNetworkModuleClient().newBuilder()
                        .cookieJar(currentClient.cookieJar())
                        .build();
                OkHttpClientProvider.setOkHttpClientFactory(factory);
                retirePreviousFactory(factory);
                setNetworkingModuleClient(networkingModule, newClient);
                log(LOG_INFO, TAG, "updateClientFactory: success (wrapped factory "
                        + installedFactory.getClass().getName() + ")");
                promise.resolve(true);
                return;
            }

            // if we are wrapping the existing client then we use it as the basis for the
            // new one
            OkHttpClient.Builder builder;
            if (wrapExisting) {
                builder = currentClient.newBuilder();
            } else {
                // Retain plain OkHttp defaults (including timeouts), but keep RN's cookie
                // bridge even if another SDK replaced the live client's cookie jar.
                builder = new OkHttpClient.Builder().cookieJar(networkingCookieJar(networkingModule));
            }

            // Preserve the base configuration independently of Approov protection, so a later
            // service can replace our layer without losing customer interceptors or settings.
            // Remove Approov from either chain to avoid retaining an old service. Approov owns
            // the pinning policy; neither customer pins nor old Approov pins are preserved.
            builder.interceptors().removeIf(ApproovClientBuilder::isApproovInterceptor);
            builder.networkInterceptors().removeIf(ApproovClientBuilder::isApproovInterceptor);
            builder.certificatePinner(CertificatePinner.DEFAULT);
            OkHttpClient baseClient = builder.build();

            // add the Approov protection to the builder
            // the builder shares the process-wide pinning interceptor and fetches no pins
            ApproovClientBuilder approovBuilder = new ApproovClientBuilder(this, null);
            approovBuilder.apply(builder);

            // build the new client
            OkHttpClient newClient = builder.build();

            // keep the base and protected snapshots separate so retiring or unwrapping this
            // factory releases the old Approov protection while preserving base settings
            ApproovRecoveredClientFactory factory = new ApproovRecoveredClientFactory(baseClient, newClient);
            OkHttpClientProvider.setOkHttpClientFactory(factory);
            retirePreviousFactory(factory);

            setNetworkingModuleClient(networkingModule, newClient);

            log(LOG_INFO, TAG, "updateClientFactory: success");
            promise.resolve(true);
        } catch (Exception e) {
            promise.reject("updateClientFactory", "Exception: " + e.getMessage(), getErrorUserInfo(false));
        }
    }

    /**
     * Sets the client on the NetworkingModule by reflection, since it has already grasped a
     * reference to the previous client. A failure is logged but not fatal: the provider
     * update still applies to clients created later.
     */
    private void setNetworkingModuleClient(NetworkingModule networkingModule, OkHttpClient newClient) {
        try {
            networkingModuleClientField().set(networkingModule, newClient);
        } catch (Exception e) {
            log(LOG_ERROR, TAG, "Failed to update NetworkingModule client via reflection: " + e.getMessage());
        }
    }

    /**
     * Performs a secure fetch bypassing any global OkHttpClient interceptors.
     * It creates an isolated OkHttpClient explicitly populated with the Approov
     * interceptor and certificate pinner, ensuring other SDKs cannot interfere.
     *
     * @param url     the requested URL
     * @param options dictionary containing headers, body, method, etc.
     * @param promise promise to be fulfilled with the response
     */
    @ReactMethod
    public void fetchWithApproov(String url, ReadableMap options, Promise promise) {
        // Run network operation in a background thread to avoid blocking JS
        new Thread(() -> {
            try {
                // 1. Build the explicit OkHttp request
                Request.Builder requestBuilder = new Request.Builder().url(url);

                String method = "GET";
                if (options != null && options.hasKey("method")) {
                    ReadableType methodType = options.getType("method");
                    if (methodType != ReadableType.Null && methodType != ReadableType.String) {
                        promise.reject("bad_request", "fetchWithApproov method must be a string when provided");
                        return;
                    }
                    if (methodType == ReadableType.String) {
                        String candidateMethod = options.getString("method");
                        if (candidateMethod != null && !candidateMethod.trim().isEmpty()) {
                            method = candidateMethod.trim();
                        }
                    }
                }

                okhttp3.RequestBody requestBody = null;
                if (options != null && options.hasKey("body")) {
                    ReadableType bodyType = options.getType("body");
                    if (bodyType != ReadableType.Null && bodyType != ReadableType.String) {
                        promise.reject("bad_request", "fetchWithApproov body must be a string when provided");
                        return;
                    }
                    if (bodyType == ReadableType.String) {
                        String bodyString = options.getString("body");
                        requestBody = okhttp3.RequestBody.create(null, bodyString);
                    }
                }

                // If the user has omitted a body, but the method is one that OkHttp requires
                // a body for (like POST/PUT/etc), we must provide an empty body instead of null
                // to avoid an IllegalArgumentException. This does NOT clear existing content
                // because it only runs if requestBody is still null.
                if (requestBody == null && (method.equalsIgnoreCase("POST") ||
                        method.equalsIgnoreCase("PUT") ||
                        method.equalsIgnoreCase("PATCH") ||
                        method.equalsIgnoreCase("PROPPATCH"))) {
                    requestBody = okhttp3.RequestBody.create(null, new byte[0]);
                }

                // Add headers if provided
                if (options != null && options.hasKey("headers")) {
                    ReadableType headersType = options.getType("headers");
                    if (headersType != ReadableType.Null && headersType != ReadableType.Map) {
                        promise.reject("bad_request", "fetchWithApproov headers must be an object when provided");
                        return;
                    }
                    if (headersType == ReadableType.Map) {
                        ReadableMap headersMap = options.getMap("headers");
                        for (Map.Entry<String, Object> entry : headersMap.toHashMap().entrySet()) {
                            Object value = entry.getValue();
                            if (value != null) {
                                if (!(value instanceof String)) {
                                    promise.reject("bad_request", "fetchWithApproov header values must be strings");
                                    return;
                                }
                                requestBuilder.addHeader(entry.getKey(), (String) value);
                            }
                        }
                    }
                }

                requestBuilder.method(method, requestBody);
                Request request = requestBuilder.build();

                // 2. Build the cleanly isolated Approov OkHttpClient
                OkHttpClient.Builder clientBuilder = new OkHttpClient.Builder();
                // shares the process-wide pinning interceptor; building it fetches no pins
                ApproovClientBuilder approovBuilder = new ApproovClientBuilder(this, null);
                approovBuilder.apply(clientBuilder);
                OkHttpClient secureClient = clientBuilder.build();

                // 3. Execute request safely and always close the response to release
                // the underlying connection.
                try (Response response = secureClient.newCall(request).execute()) {
                    // 4. Format the response for React Native
                    WritableMap responseMap = safeCreateMap();
                    responseMap.putInt("status", response.code());

                    WritableMap responseHeaders = safeCreateMap();
                    for (String headerName : response.headers().names()) {
                        responseHeaders.putString(headerName, response.header(headerName));
                    }
                    responseMap.putMap("headers", responseHeaders);

                    if (response.body() != null) {
                        responseMap.putString("body", response.body().string());
                    } else {
                        responseMap.putString("body", "");
                    }

                    promise.resolve(responseMap);
                }

            } catch (Exception e) {
                log(LOG_ERROR, TAG, "fetchWithApproov failed: " + e.getMessage());
                promise.reject("network_error", e.getMessage(), e);
            }
        }).start();
    }

    /**
     * iOS-specific method to set the max reswizzle attempts.
     * This is a no-op on Android since the OkHttp integration
     * does not rely on method swizzling or +load races.
     *
     * @param attempts the maximum number of recovery attempts.
     */
    @ReactMethod
    public void setMaxReswizzleAttempts(Integer attempts) {
        log(LOG_DEBUG, TAG, "setMaxReswizzleAttempts: no-op on Android");
    }

    /**
     * iOS-specific method to get the max reswizzle attempts.
     * Always returns 0 on Android since swizzling is not used.
     *
     * @param promise promise to be fulfilled with 0
     */
    @ReactMethod
    public void getMaxReswizzleAttempts(Promise promise) {
        promise.resolve(0);
    }

    /**
     * Exposes the native Approov logging facility to Javascript.
     * 
     * @param message the string message to log natively
     * @param level   the integer log level (e.g., ApproovService.Log.INFO)
     */
    @ReactMethod
    public void logMessage(String message, Integer level) {
        int mappedLevel = (level != null) ? level : LOG_INFO;
        log(mappedLevel, TAG, "JS: " + (message != null ? message : "null"));
    }
}
