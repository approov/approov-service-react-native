//
// MIT License
// 
// Copyright (c) 2016-present, Approov Ltd.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files
// (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge,
// publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so,
// subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
// 
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
// MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR
// ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH
// THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

package io.approov.reactnative;

import android.util.Base64;

import io.approov.internal.reactnative.bouncycastle.asn1.ASN1InputStream;
import io.approov.internal.reactnative.bouncycastle.asn1.ASN1Integer;
import io.approov.internal.reactnative.bouncycastle.asn1.ASN1Sequence;

import java.io.IOException;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

import com.criticalblue.approovsdk.Approov;

import io.approov.internal.reactnative.util.http.sfv.ByteSequenceItem;
import io.approov.internal.reactnative.util.http.sfv.Dictionary;
import io.approov.internal.reactnative.util.http.sfv.ListElement;
import io.approov.internal.reactnative.util.sig.ComponentProvider;
import io.approov.internal.reactnative.util.sig.SignatureBaseBuilder;
import io.approov.internal.reactnative.util.sig.SignatureParameters;
import okhttp3.HttpUrl;
import okhttp3.Request;
import okhttp3.RequestBody;
import okio.Buffer;
import okio.ByteString;

/**
 * Provides a base implementation of message signing for Approov when using
 * OkHttp requests. This class provides mechanisms to configure and apply
 * message signatures to HTTP requests based on specified parameters and
 * algorithms. The default factory produces the install signature, and
 * setUseInstallAndAccountMessageSigning adds the account signature as a second
 * member of the same Signature and Signature-Input headers. Use combined() to
 * get a signer with both signatures.
 */
public class ApproovDefaultMessageSigning implements ApproovServiceMutator {
    // logging tag
    private static final String TAG = "ApproovMsgSign";

    /**
     * Constant for the SHA-256 digest algorithm (used for body digests).
     */
    public static final String DIGEST_SHA256 = "sha-256";

    /**
     * Constant for the SHA-512 digest algorithm (used for body digests).
     */
    public static final String DIGEST_SHA512 = "sha-512";

    /**
     * Constant for the ECDSA P-256 with SHA-256 algorithm (used when signing with
     * install private key).
     */
    public final static String ALG_ES256 = "ecdsa-p256-sha256";

    /**
     * Constant for the HMAC with SHA-256 algorithm (used when signing with the
     * account signing key).
     */
    public final static String ALG_HS256 = "hmac-sha256";

    /**
     * The default factory for generating signature parameters.
     */
    protected SignatureParametersFactory defaultFactory;

    /**
     * A map of host-specific factories for generating signature parameters.
     */
    protected final Map<String, SignatureParametersFactory> hostFactories;

    // the Signature dictionary member name for the install message signature
    private static final String SIG_ID_INSTALL = "install";

    // the Signature dictionary member name for the account message signature
    private static final String SIG_ID_ACCOUNT = "account";

    // true once a missing install signature, a missing account signature, and a request sent unsigned have
    // been logged at a visible level, after which they are logged at debug level
    private static final AtomicBoolean installMissingLogged = new AtomicBoolean();
    private static final AtomicBoolean accountMissingLogged = new AtomicBoolean();
    private static final AtomicBoolean unsignedLogged = new AtomicBoolean();

    // clears the once per process flags of the missing signature logs
    static void resetMissingSignatureLogsForTesting() {
        installMissingLogged.set(false);
        accountMissingLogged.set(false);
        unsignedLogged.set(false);
    }

    // the mutator whose decisions the signer makes, or null for the ApproovServiceMutator.DEFAULT decisions
    private final ApproovServiceMutator decisions;

    /**
     * Constructs an instance of {@code ApproovDefaultMessageSigning}, which makes the
     * ApproovServiceMutator.DEFAULT decisions.
     */
    public ApproovDefaultMessageSigning() {
        hostFactories = new HashMap<>();
        decisions = null;
    }

    /**
     * Constructs a message signing service mutator with no factory that makes the decisions of another
     * mutator, such as ApproovServiceMutator.ALWAYS_PROCEED or your own. Every decision hook calls the hook
     * of that mutator. The processed request hook calls the processed request hook of that mutator first
     * and then signs the result. Nothing is signed until a default factory or a host factory is set.
     *
     * @param decisions is the mutator whose decisions are to be made
     * @throws IllegalArgumentException if decisions is null
     */
    ApproovDefaultMessageSigning(ApproovServiceMutator decisions) {
        if (decisions == null)
            throw new IllegalArgumentException("decisions must not be null");
        hostFactories = new HashMap<>();
        this.decisions = decisions;
    }

    /**
     * Gets a new message signing service mutator that adds both the install and the account signature to
     * every request carrying the Approov token header, and makes the decisions of the given mutator, such
     * as ApproovServiceMutator.CLOSE_FAILURE, ApproovServiceMutator.ALWAYS_PROCEED or your own. A signature
     * that cannot be produced is left out and the request goes ahead with the other one, or unsigned.
     * Install it with ApproovService.setServiceMutator.
     *
     * @param decisions is the mutator whose decisions are to be made
     * @return a new signer with the default factory set to sign with both signatures
     * @throws IllegalArgumentException if decisions is null
     */
    public static ApproovDefaultMessageSigning combined(ApproovServiceMutator decisions) {
        return new ApproovDefaultMessageSigning(decisions).setDefaultFactory(
                generateDefaultSignatureParametersFactory().setUseInstallAndAccountMessageSigning());
    }

    /**
     * Gets a new message signing service mutator that adds both the install and the account signature and
     * makes the ApproovServiceMutator.DEFAULT decisions.
     *
     * @return a new signer with the default factory set to sign with both signatures
     */
    public static ApproovDefaultMessageSigning combined() {
        return combined(ApproovServiceMutator.DEFAULT);
    }

    @Override
    public String toString() {
        if (decisions == null)
            return "ApproovDefaultMessageSigning";
        return "ApproovDefaultMessageSigning(" + decisions + ")";
    }

    /**
     * Gets the mutator whose decisions the signer makes.
     *
     * @return the mutator given to the constructor, or ApproovServiceMutator.DEFAULT
     */
    private ApproovServiceMutator decisions() {
        return (decisions != null) ? decisions : ApproovServiceMutator.DEFAULT;
    }

    @Override
    public void handlePrecheckResult(Approov.TokenFetchResult approovResults) throws ApproovException {
        decisions().handlePrecheckResult(approovResults);
    }

    @Override
    public void handleFetchTokenResult(Approov.TokenFetchResult approovResults) throws ApproovException {
        decisions().handleFetchTokenResult(approovResults);
    }

    @Override
    public void handleFetchSecureStringResult(Approov.TokenFetchResult approovResults, String operation, String key)
            throws ApproovException {
        decisions().handleFetchSecureStringResult(approovResults, operation, key);
    }

    @Override
    public void handleFetchCustomJWTResult(Approov.TokenFetchResult approovResults) throws ApproovException {
        decisions().handleFetchCustomJWTResult(approovResults);
    }

    @Override
    public boolean handleInterceptorShouldProcessRequest(ApproovService service, Request request)
            throws ApproovException {
        return decisions().handleInterceptorShouldProcessRequest(service, request);
    }

    @Override
    public boolean handleInterceptorFetchTokenResult(ApproovService service, Approov.TokenFetchResult approovResults,
            String url) throws ApproovException {
        return decisions().handleInterceptorFetchTokenResult(service, approovResults, url);
    }

    @Override
    public boolean handleInterceptorHeaderSubstitutionResult(ApproovService service,
            Approov.TokenFetchResult approovResults, String header) throws ApproovException {
        return decisions().handleInterceptorHeaderSubstitutionResult(service, approovResults, header);
    }

    @Override
    public boolean handleInterceptorQueryParamSubstitutionResult(ApproovService service,
            Approov.TokenFetchResult approovResults, String queryKey) throws ApproovException {
        return decisions().handleInterceptorQueryParamSubstitutionResult(service, approovResults, queryKey);
    }

    @Override
    public boolean handlePinningShouldProcessRequest(Request request) {
        return decisions().handlePinningShouldProcessRequest(request);
    }

    /**
     * Sets the default factory for generating signature parameters.
     *
     * @param factory The factory to set as the default.
     * @return The current instance for method chaining.
     */
    public ApproovDefaultMessageSigning setDefaultFactory(SignatureParametersFactory factory) {
        this.defaultFactory = factory;
        return this;
    }

    /**
     * Associates a specific host with a factory for generating signature
     * parameters.
     *
     * @param hostName The host name.
     * @param factory  The factory to associate with the host.
     * @return The current instance for method chaining.
     */
    public ApproovDefaultMessageSigning putHostFactory(String hostName, SignatureParametersFactory factory) {
        this.hostFactories.put(hostName, factory);
        return this;
    }

    /**
     * Builds the signature parameters for a given request.
     *
     * @param provider The component provider for the request.
     * @param changes  The request mutations to apply.
     * @return The generated {@link SignatureParameters}, or {@code null} if no
     *         factory is available.
     */
    protected SignatureParameters buildSignatureParameters(OkHttpComponentProvider provider,
            ApproovRequestMutations changes) {
        SignatureParametersFactory factory = factoryFor(provider);
        if (factory == null) {
            return null;
        }
        return factory.buildSignatureParameters(provider, changes);
    }

    /**
     * Selects the factory for a request, which is the factory of its host if there is one or otherwise
     * the default factory.
     *
     * @param provider is the component provider for the request
     * @return the factory, or null if none applies
     */
    private SignatureParametersFactory factoryFor(OkHttpComponentProvider provider) {
        SignatureParametersFactory factory = hostFactories.get(provider.getHost());
        return (factory != null) ? factory : defaultFactory;
    }

    /**
     * Converts one part, encoded as an ASN1Integer, of an ASN.1 DER encoded ES256
     * signature to a byte array of
     * exactly 32 bytes. Throws IllegalArgumentException if this is not possible.
     *
     * @param bytesAsASN1Integer The ASN1Integer to convert.
     * @return A byte array of length 32, containing the raw bytes of the signature
     *         part.
     * @throws IllegalArgumentException if the ASN1Integer is not representing a 32
     *                                  byte array.
     */
    private static byte[] to32ByteArray(ASN1Integer bytesAsASN1Integer) {
        BigInteger bytesAsBigInteger = bytesAsASN1Integer.getValue();
        byte[] bytes = bytesAsBigInteger.toByteArray();
        byte[] bytes32;
        if (bytes.length < 32) {
            bytes32 = new byte[32];
            System.arraycopy(bytes, 0, bytes32, 32 - bytes.length, bytes.length);
        } else if (bytes.length == 32) {
            bytes32 = bytes;
        } else if (bytes.length == 33 && bytes[0] == 0) {
            bytes32 = new byte[32];
            System.arraycopy(bytes, 1, bytes32, 0, 32);
        } else {
            throw new IllegalArgumentException("Not an ASN.1 DER ES256 signature part");
        }
        return bytes32;
    }

    /**
     * Obtains the install-scoped message signature for the supplied signature base.
     * This hook exists so tests can override just the SDK lookup while still
     * exercising the real signing logic.
     *
     * @param message The signature base to sign.
     * @return The base64-encoded ASN.1 DER install signature.
     * @throws ApproovException If the SDK cannot provide a signature.
     */
    protected String getInstallMessageSignature(String message) throws ApproovException {
        return ApproovService.getInstallMessageSignature(message);
    }

    /**
     * Obtains the account-scoped message signature for the supplied signature base.
     * This hook exists so tests can override just the SDK lookup while still
     * exercising the real signing logic.
     *
     * @param message The signature base to sign.
     * @return The base64-encoded account signature.
     * @throws ApproovException If the SDK cannot provide a signature.
     */
    protected String getAccountMessageSignature(String message) throws ApproovException {
        return ApproovService.getAccountMessageSignature(message);
    }

    /**
     * Decodes the supplied base64 signature payload. This hook exists so tests can
     * supply a JVM-friendly decoder while production continues to use the Android
     * platform implementation.
     *
     * @param base64 The base64-encoded signature payload.
     * @return The decoded bytes.
     */
    protected byte[] decodeBase64(String base64) {
        return Base64.decode(base64, Base64.NO_WRAP);
    }

    /**
     * Gets the request to send unsigned after signing started: the request with its own headers, so
     * without a Content-Digest the signer added, but with the copy of the body a digest read, as the
     * original body may be readable only once.
     *
     * @param request is the request given to the signer
     * @param provider is the component provider, which holds any body copy
     * @return the request to send unsigned
     */
    private static Request unsignedRequest(Request request, OkHttpComponentProvider provider) {
        RequestBody body = provider.getRequest().body();
        if (body == request.body())
            return request;
        return request.newBuilder().method(request.method(), body).build();
    }

    /**
     * Logs a message-signing failure that should not abort the request.
     *
     * <p>Fail-open/fail-closed rule for message signing: a failure to obtain or
     * encode any signature proceeds with the request unsigned via this helper:
     * signature unavailability, base64 and ASN.1/DER decode failures, and header
     * serialization failures all take this path, because they mean the signature
     * could not be produced, not that the request is untrustworthy. When only one
     * of several signatures is missing, the request is signed with the others. Exactly two
     * cases fail closed and abort the request by throwing: an unsupported
     * signature algorithm, and a required body digest that cannot be created.
     * Both indicate the caller asked for a guarantee that cannot be honoured, so
     * sending the request unsigned would silently weaken it.
     *
     * <p>The first request sent unsigned is logged as an error, and later ones at debug level.
     *
     * @param request The original request to forward unsigned.
     * @param reason  The reason signing was skipped.
     * @param cause   Optional failure cause.
     * @return The original request.
     */
    private Request proceedUnsigned(Request request, String reason, Throwable cause) {
        // only the first request sent unsigned is logged as an error, so that the log is not flooded
        int level = unsignedLogged.compareAndSet(false, true) ? ApproovService.LOG_ERROR : ApproovService.LOG_DEBUG;
        ApproovService.log(level, TAG, reason, cause);
        return request;
    }

    /**
     * Produces the install message signature over the given message as the raw 64 byte r||s value that
     * ecdsa-p256-sha256 requires.
     *
     * @param message is the signature base
     * @param missing receives the signature identifier, with any failure cause, if the signature is not
     *                available
     * @return the signature bytes, or null if not available
     */
    private byte[] installSignature(String message, Map<String, Throwable> missing) {
        String base64;
        try {
            base64 = getInstallMessageSignature(message);
        } catch (ApproovException e) {
            missing.put(SIG_ID_INSTALL, e);
            return null;
        }
        if ((base64 == null) || base64.isEmpty()) {
            missing.put(SIG_ID_INSTALL, null);
            return null;
        }
        byte[] signature;
        try {
            signature = decodeBase64(base64);
        } catch (RuntimeException e) {
            missing.put(SIG_ID_INSTALL, e);
            return null;
        }
        // decode the signature from ASN.1 DER format and combine r and s into a single byte array
        try (ASN1InputStream asn1InputStream = new ASN1InputStream(signature)) {
            ASN1Sequence sequence = (ASN1Sequence) asn1InputStream.readObject();
            byte[] rBytes = to32ByteArray((ASN1Integer) sequence.getObjectAt(0));
            byte[] sBytes = to32ByteArray((ASN1Integer) sequence.getObjectAt(1));
            byte[] raw = new byte[rBytes.length + sBytes.length];
            System.arraycopy(rBytes, 0, raw, 0, rBytes.length);
            System.arraycopy(sBytes, 0, raw, rBytes.length, sBytes.length);
            return raw;
        } catch (Exception e) {
            missing.put(SIG_ID_INSTALL, e);
            return null;
        }
    }

    /**
     * Produces the account message signature over the given message, which may not be available as the
     * account key is only delivered on a successful attestation.
     *
     * @param message is the signature base
     * @param missing receives the signature identifier, with any failure cause, if the signature is not
     *                available
     * @return the signature bytes, or null if not available
     */
    private byte[] accountSignature(String message, Map<String, Throwable> missing) {
        String base64;
        try {
            base64 = getAccountMessageSignature(message);
        } catch (ApproovException e) {
            missing.put(SIG_ID_ACCOUNT, e);
            return null;
        }
        if ((base64 == null) || base64.isEmpty()) {
            missing.put(SIG_ID_ACCOUNT, null);
            return null;
        }
        byte[] signature;
        try {
            signature = decodeBase64(base64);
        } catch (RuntimeException e) {
            missing.put(SIG_ID_ACCOUNT, e);
            return null;
        }
        if (signature == null)
            missing.put(SIG_ID_ACCOUNT, null);
        return signature;
    }

    /**
     * Adds message signature to requests that have passed through the Approov
     * interceptor. The request is only modified to include message signature
     * headers if an ApproovToken has been added to the request and if there is
     * a defined SignatureParameter factory for the request.
     *
     * @param service The ApproovService instance.
     * @param request The original HTTP request.
     * @param changes The request mutations that were applied by the Approov
     *                interceptor.
     * @return The processed HTTP request with the signature headers added.
     * @throws ApproovException If an error occurs during processing.
     */
    @Override
    public Request handleInterceptorProcessedRequest(ApproovService service, Request request,
            ApproovRequestMutations changes)
            throws ApproovException {
        // the decisions make their changes before signing, so that the signature covers them
        Request processed = decisions().handleInterceptorProcessedRequest(service, request, changes);
        if (processed == null) {
            return null;
        }
        return processedRequest(processed, changes);
    }

    /**
     * @deprecated Use ApproovServiceMutator.handleInterceptorProcessedRequest
     *             instead.
     *
     *             Currently the method is implemented to maintain backwards
     *             compatibility. A future release will move the implementation
     *             to the ApproovServiceMutator.handleInterceptorProcessedRequest
     *             method.
     */
    @Deprecated
    public Request processedRequest(Request request, ApproovRequestMutations changes) throws ApproovException {
        if (changes == null || changes.getTokenHeaderKey() == null) {
            // the request doesn't have an Approov token, so we don't need to sign it
            return request;
        }
        // generate and add a message signature
        // a body digest replaces the body with the bytes it read, which an unsigned request must
        // also send (see unsignedRequest)
        OkHttpComponentProvider provider = new OkHttpComponentProvider(request);
        SignatureParameters params;
        try {
            params = buildSignatureParameters(provider, changes);
        } catch (IllegalStateException e) {
            // a required body digest that cannot be created is the app's configuration error, so
            // it fails the request
            throw e;
        } catch (RuntimeException e) {
            // any other failure, such as in a custom factory, sends the request unsigned
            return proceedUnsigned(unsignedRequest(request, provider),
                    "Message signing: the signature parameters were not created. The request is sent unsigned.", e);
        }
        if (params == null) {
            // No sig to be added to the request; return the original request.
            return request;
        }

        // determine the algorithms to sign with, which is the algorithm the parameters set or otherwise the
        // algorithms configured on the factory for the request
        List<String> algs;
        if (params.getAlg() != null) {
            algs = Collections.singletonList(params.getAlg());
        } else {
            SignatureParametersFactory factory = factoryFor(provider);
            algs = (factory != null) ? factory.getAlgs() : Collections.singletonList(ALG_ES256);
        }
        for (String alg : algs) {
            if (!ALG_ES256.equals(alg) && !ALG_HS256.equals(alg))
                throw new IllegalStateException("Unsupported algorithm identifier: " + alg);
        }

        // generate a signature per algorithm over the same covered components, each with its own signature
        // base since the base includes the algorithm
        Map<String, ListElement<?>> signatures = new LinkedHashMap<>();
        Map<String, ListElement<?>> signatureInputs = new LinkedHashMap<>();
        Map<String, String> messages = new LinkedHashMap<>();
        // the signatures that could not be produced, with any failure cause
        Map<String, Throwable> missing = new LinkedHashMap<>();
        for (String alg : algs) {
            SignatureParameters algParams = new SignatureParameters(params).setAlg(alg);
            String message;
            try {
                message = new SignatureBaseBuilder(algParams, provider).createSignatureBase();
            } catch (RuntimeException e) {
                return proceedUnsigned(unsignedRequest(request, provider),
                        "Message signing: the signature base was not created. The request is sent unsigned.", e);
            }
            // WARNING never log the message as it contains an Approov token which provides
            // access to your API.
            String sigId = ALG_ES256.equals(alg) ? SIG_ID_INSTALL : SIG_ID_ACCOUNT;
            byte[] signature = ALG_ES256.equals(alg) ? installSignature(message, missing)
                    : accountSignature(message, missing);
            if (signature == null) {
                // this signature could not be produced so we proceed with any other
                continue;
            }
            signatures.put(sigId, ByteSequenceItem.valueOf(signature));
            signatureInputs.put(sigId, algParams.toComponentValue());
            messages.put(sigId, message);
        }
        if (signatures.isEmpty()) {
            Throwable cause = missing.isEmpty() ? null : missing.values().iterator().next();
            return proceedUnsigned(unsignedRequest(request, provider),
                    "Message signing: no signature is available. The request is sent unsigned.", cause);
        }
        for (Map.Entry<String, Throwable> entry : missing.entrySet()) {
            AtomicBoolean logged = SIG_ID_INSTALL.equals(entry.getKey()) ? installMissingLogged : accountMissingLogged;
            int level = logged.compareAndSet(false, true) ? ApproovService.LOG_WARN : ApproovService.LOG_DEBUG;
            ApproovService.log(level, TAG, "Message signing: the " + entry.getKey()
                    + " signature is not available. The request is signed without it.", entry.getValue());
        }

        String sigHeader;
        String sigInputHeader;
        try {
            sigHeader = Dictionary.valueOf(signatures).serialize();
            sigInputHeader = Dictionary.valueOf(signatureInputs).serialize();
        } catch (RuntimeException e) {
            return proceedUnsigned(unsignedRequest(request, provider),
                    "Message signing: the signature headers were not created. The request is sent unsigned.", e);
        }

        // Debugging - log the message and signature-related headers
        // WARNING never log the message in production code as it contains the Approov
        // token which allows API access
        // Log.d(TAG, "Message Value - Signature Message: " + message);
        // Log.d(TAG, "Message Header - Signature: " + sigHeader);
        // Log.d(TAG, "Message Header Signature-Input: " + sigInputHeader);

        // Update the request from the one held by the component provider as the
        // signature builder
        // may have modified it.
        Request.Builder signedBuilder = provider.getRequest().newBuilder()
                .header("Signature", sigHeader)
                .header("Signature-Input", sigInputHeader);
        if (params.isDebugMode()) {
            try {
                // a single signature keeps the sha-256 member, while each of several has its own member
                MessageDigest digestBuilder = MessageDigest.getInstance("SHA-256");
                Map<String, ListElement<?>> digests = new LinkedHashMap<>();
                for (Map.Entry<String, String> entry : messages.entrySet()) {
                    digestBuilder.reset();
                    byte[] digest = digestBuilder.digest(entry.getValue().getBytes(StandardCharsets.UTF_8));
                    String key = (messages.size() == 1) ? DIGEST_SHA256 : entry.getKey();
                    digests.put(key, ByteSequenceItem.valueOf(digest));
                }
                String digestHeader = Dictionary.valueOf(digests).serialize();
                signedBuilder.header("Signature-Base-Digest", digestHeader);
            } catch (RuntimeException | NoSuchAlgorithmException e) {
                ApproovService.log(ApproovService.LOG_ERROR, TAG, "Failed to add debug signature base digest", e);
            }
        } else {
            signedBuilder.removeHeader("Signature-Base-Digest");
        }
        Request signed = signedBuilder.build();

        // WARNING never log the full request as it contains an Approov token which
        // provides access to your API
        // Log.d(TAG, "Request String: " + signed.toString());
        return signed;
    }

    /**
     * Generates a default {@link SignatureParametersFactory} with predefined
     * settings.
     *
     * @return A new instance of {@link SignatureParametersFactory}.
     */
    public static SignatureParametersFactory generateDefaultSignatureParametersFactory() {
        return generateDefaultSignatureParametersFactory(null);
    }

    /**
     * Generates a default {@link SignatureParametersFactory} with optional base
     * parameters.
     *
     * @param baseParametersOverride The base parameters to override, or
     *                               {@code null} to use defaults.
     * @return A new instance of {@link SignatureParametersFactory}.
     */
    public static SignatureParametersFactory generateDefaultSignatureParametersFactory(
            SignatureParameters baseParametersOverride) {
        // default expiry seconds - must encompass worst case request retry
        // time and clock skew
        long defaultExpiresLifetime = 15;
        SignatureParameters baseParameters;
        if (baseParametersOverride != null) {
            baseParameters = baseParametersOverride;
        } else {
            baseParameters = new SignatureParameters()
                    .addComponentIdentifier(ComponentProvider.DC_METHOD)
                    .addComponentIdentifier(ComponentProvider.DC_TARGET_URI);
        }
        return new SignatureParametersFactory()
                .setBaseParameters(baseParameters)
                .setUseInstallMessageSigning()
                .setAddCreated(true)
                .setExpiresLifetime(defaultExpiresLifetime)
                .setAddApproovTokenHeader(true)
                .setAddApproovTraceIDHeader(true)
                .addOptionalHeaders("Authorization", "Content-Length", "Content-Type")
                .setBodyDigestConfig(DIGEST_SHA256, false);
    }

    /**
     * Factory class for creating pre-request {@link SignatureParameters} with
     * configurable settings. Each request passed to the factory builds a new
     * SignatureParameters instance based on the configured settings and
     * specific for the request.
     */
    public static class SignatureParametersFactory {
        // The base parameters that are copied for every new generated message
        // signature.
        protected SignatureParameters baseParameters;
        // The algorithm to use for body digests, or null if no body digest is to be
        // used.
        protected String bodyDigestAlgorithm;
        // True if a body digest is required; body digests cannot be generated for all
        // requests - either because they have no body or because the request body is
        // one shot.
        protected boolean bodyDigestRequired;
        // True to switch to account message signing, false to use install message
        // signing.
        protected boolean useAccountMessageSigning;
        // True to produce both the install and the account message signatures, in which case
        // useAccountMessageSigning is ignored.
        protected boolean useInstallAndAccountMessageSigning;
        // True to add the "created" timestamp field to the signature parameters.
        protected boolean addCreated;
        // Expiration lifetime in seconds; if >0 the "expires" field is added to the
        // signature parameters.
        protected long expiresLifetime;
        // True to add the Approov token header to the signature parameters. This is
        // strongly advised.
        protected boolean addApproovTokenHeader;
        protected boolean addApproovTraceIDHeader;
        // Lists the headers to add to the message signature if they are present in the
        // request. (Non-optional headers should be added to the base parameters).
        protected List<String> optionalHeaders = new ArrayList<>();

        /**
         * Sets the base parameters for the factory. The base parameters are copied for
         * every new generated message signature.
         *
         * @param baseParameters The base parameters to set.
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory setBaseParameters(SignatureParameters baseParameters) {
            this.baseParameters = baseParameters;
            return this;
        }

        /**
         * Configures the body digest settings for the factory. If set, then requests
         * with bodies will have the digest created and added as a header to the request
         * with the header included in the request's message signature.
         *
         * @param bodyDigestAlgorithm The digest algorithm to use, or {@code null} to
         *                            disable.
         * @param required            Whether the body digest is required.
         * @return The current instance for method chaining.
         * @throws IllegalArgumentException If an unsupported algorithm is specified.
         */
        public SignatureParametersFactory setBodyDigestConfig(String bodyDigestAlgorithm, boolean required) {
            if (bodyDigestAlgorithm == null) {
                required = false;
            } else if (!bodyDigestAlgorithm.equals(DIGEST_SHA256)
                    && !bodyDigestAlgorithm.equals(DIGEST_SHA512)) {
                throw new IllegalArgumentException("Unsupported body digest algorithm: " + bodyDigestAlgorithm);
            }
            this.bodyDigestAlgorithm = bodyDigestAlgorithm;
            this.bodyDigestRequired = required;
            return this;
        }

        /**
         * Configures the factory to use install message signing
         *
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory setUseInstallMessageSigning() {
            this.useAccountMessageSigning = false;
            this.useInstallAndAccountMessageSigning = false;
            return this;
        }

        /**
         * Configures the factory to use account message signing.
         *
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory setUseAccountMessageSigning() {
            this.useAccountMessageSigning = true;
            this.useInstallAndAccountMessageSigning = false;
            return this;
        }

        /**
         * Configures the factory to produce both the install and the account message
         * signatures, as the members "install" and "account" of the same Signature and
         * Signature-Input headers over the same covered components. A signature that
         * cannot be produced is left out and the request is sent with the other one.
         *
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory setUseInstallAndAccountMessageSigning() {
            this.useAccountMessageSigning = false;
            this.useInstallAndAccountMessageSigning = true;
            return this;
        }

        /**
         * Gets the signature algorithms configured on this factory, in the order the
         * signatures are added.
         *
         * @return the algorithm identifiers
         */
        public List<String> getAlgs() {
            if (useInstallAndAccountMessageSigning) {
                return Arrays.asList(ALG_ES256, ALG_HS256);
            }
            return Collections.singletonList(useAccountMessageSigning ? ALG_HS256 : ALG_ES256);
        }

        /**
         * Sets whether the "created" field should be added to the signature parameters.
         * The created field holds the time the request was signed, which is the
         * server adjusted time from the Approov SDK when it is available and
         * otherwise the device clock.
         *
         * @param addCreated Whether to add the "created" field.
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory setAddCreated(boolean addCreated) {
            this.addCreated = addCreated;
            return this;
        }

        /**
         * Sets the expiration lifetime for the signature parameters. Only a
         * value >0 will cause the expires attribute to be added to the
         * SignatureParameters for a request. The expires attribute holds the
         * timestamp indicating when the message signature will expire. It is
         * equal to the created timestamp (if included) plus the expiration
         * lifetime.
         *
         * @param expiresLifetime The expiration lifetime in seconds, if <=0
         *                        no expiration is added.
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory setExpiresLifetime(long expiresLifetime) {
            this.expiresLifetime = expiresLifetime;
            return this;
        }

        /**
         * Sets whether the Approov token header should be added to the signature
         * parameters.
         *
         * @param addApproovTokenHeader Whether to add the Approov token header.
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory setAddApproovTokenHeader(boolean addApproovTokenHeader) {
            this.addApproovTokenHeader = addApproovTokenHeader;
            return this;
        }

        /**
         * Sets whether the optional Approov traceID header should be added to the
         * signature
         * parameters.
         *
         * @param addApproovTraceIDHeader Whether to add the Approov traceID header.
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory setAddApproovTraceIDHeader(boolean addApproovTraceIDHeader) {
            this.addApproovTraceIDHeader = addApproovTraceIDHeader;
            return this;
        }

        /**
         * Adds optional headers to the signature parameters. Headers
         * configured as optional are added to the generated
         * SignatureParameters if the target request includes the header
         * otherwise they are ignored.
         *
         * @param headers The headers to add.
         * @return The current instance for method chaining.
         */
        public SignatureParametersFactory addOptionalHeaders(String... headers) {
            if (this.optionalHeaders == null) {
                this.optionalHeaders = new ArrayList<>(Arrays.asList(headers));
            } else {
                this.optionalHeaders.addAll(Arrays.asList(headers));
            }
            return this;
        }

        /**
         * Generates a body digest for the request if possible.
         *
         * @param provider          The component provider for the request.
         * @param requestParameters The signature parameters to update.
         * @return {@code true} if the body digest was successfully generated,
         *         {@code false} otherwise.
         */
        protected boolean generateBodyDigest(OkHttpComponentProvider provider, SignatureParameters requestParameters) {
            RequestBody body = provider.request.body();
            // ignore null bodies, one shot or duplex bodies, or bodies of unknown length as these
            // will
            // likely require more specific knowledge
            if (body == null || body.isOneShot() || body.isDuplex()) {
                return false;
            } else {
                try {
                    if (body.contentLength() <= 0) {
                        return false;
                    }
                } catch (IOException e) {
                    // ignore bodies that can't be interrogated
                    return false;
                }
            }

            // grab the body data
            final Buffer buffer = new Buffer();
            try {
                body.writeTo(buffer);
            } catch (IOException e) {
                // ignore bodies that can't be interrogated
                return false;
            }
            // calculate the digest
            ByteString digest;
            switch (bodyDigestAlgorithm) {
                case DIGEST_SHA256:
                    digest = buffer.sha256();
                    break;
                case DIGEST_SHA512:
                    digest = buffer.sha512();
                    break;
                default:
                    return false;
            }
            // generate the header value
            Dictionary digestHeader = Dictionary.valueOf(Map.of(
                    bodyDigestAlgorithm, ByteSequenceItem.valueOf(digest.toByteArray())));

            // add the digest to the request, which from now on carries the bytes that were hashed: a
            // body may be readable only once without saying so (React Native wraps a one-shot file
            // upload in a ProgressRequestBody that does not report isOneShot), and it must not
            // change between the digest and the send
            Request request = provider.getRequest();
            RequestBody hashed = RequestBody.create(buffer.readByteString(), body.contentType());
            request = request.newBuilder()
                    .method(request.method(), hashed)
                    .header("Content-Digest", digestHeader.serialize())
                    .build();
            provider.setRequest(request);
            // add the header to the SignatureParameters
            requestParameters.addComponentIdentifier("Content-Digest");
            return true;
        }

        /**
         * Builds the signature parameters for a given request.
         *
         * @param provider The component provider for the request.
         * @param changes  The request mutations to apply.
         * @return The generated {@link SignatureParameters}.
         * @throws IllegalStateException If required parameters cannot be generated.
         */
        protected SignatureParameters buildSignatureParameters(OkHttpComponentProvider provider,
                ApproovRequestMutations changes) {
            SignatureParameters requestParameters = new SignatureParameters(baseParameters);
            // with both signatures the algorithm is left unset, so that the signer makes one signature
            // per algorithm over these same parameters
            if (!useInstallAndAccountMessageSigning) {
                requestParameters.setAlg(useAccountMessageSigning ? ALG_HS256 : ALG_ES256);
            }
            if (addCreated || expiresLifetime > 0) {
                long currentTime = ApproovService.signatureTimeMillis() / 1000;
                if (addCreated) {
                    requestParameters.setCreated(currentTime);
                }
                if (expiresLifetime > 0) {
                    requestParameters.setExpires(currentTime + expiresLifetime);
                }
            }
            if (addApproovTokenHeader) {
                requestParameters.addComponentIdentifier(changes.getTokenHeaderKey());
            }
            if (addApproovTraceIDHeader && changes.getTraceIDHeaderKey() != null) {
                requestParameters.addComponentIdentifier(changes.getTraceIDHeaderKey());
            }
            for (String headerName : optionalHeaders) {
                if (provider.hasField(headerName)) {
                    requestParameters.addComponentIdentifier(headerName);
                }
            }
            if (bodyDigestAlgorithm != null) {
                if (!generateBodyDigest(provider, requestParameters) && bodyDigestRequired) {
                    throw new IllegalStateException("Failed to create required body digest");
                }
            }
            return requestParameters;
        }
    }

    /**
     * OkHttpComponentProvider implements the ComponentProvider interface for
     * OkHttp3 requests.
     */
    protected static final class OkHttpComponentProvider implements ComponentProvider {
        private Request request;

        private HttpUrl okURL;

        /**
         * Constructs an instance of {@code OkHttpComponentProvider}.
         *
         * @param request The OkHttp request to wrap.
         */
        OkHttpComponentProvider(Request request) {
            this.request = request;
            this.okURL = request.url();
        }

        public Request getRequest() {
            return request;
        }

        public void setRequest(Request request) {
            this.request = request;
            this.okURL = request.url();
        }

        @Override
        public String getMethod() {
            return request.method();
        }

        // the host of the request, without a port, which selects a host factory
        String getHost() {
            return okURL.host();
        }

        @Override
        public String getAuthority() {
            // the host, which OkHttp keeps in lowercase, and any port that is not the default of the
            // scheme (RFC 9421 section 2.2.3)
            String host = okURL.host();
            String authority = (host.indexOf(':') >= 0) ? "[" + host + "]" : host;
            if (okURL.port() != HttpUrl.defaultPort(okURL.scheme()))
                authority += ":" + okURL.port();
            return authority;
        }

        @Override
        public String getScheme() {
            return okURL.scheme();
        }

        @Override
        public String getTargetUri() {
            // the URL as OkHttp sends it, which never has a default port, without the user info and the
            // fragment, which are never sent; it is not parsed again, as java.net.URI re-encodes
            // characters OkHttp sends as they are
            String url = okURL.toString();
            if (!okURL.encodedUsername().isEmpty() || !okURL.encodedPassword().isEmpty()) {
                // OkHttp encodes "@" in the user info, so the first "@" after the scheme ends it
                int start = url.indexOf("://") + 3;
                url = url.substring(0, start) + url.substring(url.indexOf('@', start) + 1);
            }
            String fragment = okURL.encodedFragment();
            if (fragment != null)
                url = url.substring(0, url.length() - fragment.length() - 1);
            return url;
        }

        @Override
        public String getRequestTarget() {
            String query = okURL.encodedQuery();
            return (query == null) ? getPath() : getPath() + "?" + query;
        }

        @Override
        public String getPath() {
            String encodedPath = okURL.encodedPath();
            if (encodedPath == null || encodedPath.isEmpty()) {
                return "/";
            }
            return encodedPath;
        }

        @Override
        public String getQuery() {
            // the query with its leading "?", which is the only value for a request without a query
            // (RFC 9421 section 2.2.7)
            String query = okURL.encodedQuery();
            return (query == null) ? "?" : "?" + query;
        }

        @Override
        public String getQueryParam(String name) {
            List<String> values = okURL.queryParameterValues(name);
            if (values.isEmpty()) {
                throw new IllegalArgumentException("Could not find query parameter named " + name);
            } else if (values.size() > 1) {
                // From Section 2.2.8 of the spec: If a parameter name occurs multiple times in
                // a request, the
                // named query parameter MUST NOT be included. If multiple parameters are common
                // within
                // an application, it is RECOMMENDED to sign the entire query string using the
                // @query
                // component identifier defined in Section 2.2.7.

                // to indicate that a query param must not be included, we return null
                return null;
            }
            return values.get(0);
        }

        @Override
        public String getStatus() {
            throw new IllegalStateException("Only requests are supported");
        }

        @Override
        public boolean hasField(String name) {
            List<String> headers = request.headers(name);
            return !headers.isEmpty();
        }

        @Override
        public String getField(String name) {
            List<String> headers = request.headers(name);
            return ComponentProvider.combineFieldValues(headers);
        }

        @Override
        public boolean hasBody() {
            return request.body() != null;
        }
    }
}
