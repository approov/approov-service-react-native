package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;

import android.util.Base64;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;

import okhttp3.MediaType;
import okhttp3.Request;
import okhttp3.RequestBody;
import okio.Buffer;
import okio.BufferedSink;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * The body digest of a signed request covers the bytes the request then sends, and reading the body
 * for the digest never leaves a body that can only be read once without its content. Runs without
 * the mini-SDK.
 */
public class SigningBodyTest {
    private static final byte[] CONTENT = "file-bytes".getBytes(StandardCharsets.UTF_8);

    private MockedStatic<Base64> base64;

    @Before
    public void setUp() {
        // the unit test android.jar has no Base64 implementation
        base64 = mockStatic(Base64.class);
        base64.when(() -> Base64.encodeToString(any(byte[].class), anyInt())).thenAnswer(invocation ->
                java.util.Base64.getEncoder().encodeToString(invocation.getArgument(0)));
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting();
    }

    @After
    public void tearDown() {
        base64.close();
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting();
    }

    // a body that can be written once, as React Native's ProgressRequestBody around a file upload,
    // which does not report that it is one-shot
    private static final class ReadOnceBody extends RequestBody {
        private boolean read;

        @Override
        public MediaType contentType() {
            return MediaType.get("application/octet-stream");
        }

        @Override
        public long contentLength() {
            return CONTENT.length;
        }

        @Override
        public void writeTo(BufferedSink sink) throws IOException {
            if (read)
                throw new IOException("Stream Closed");
            read = true;
            sink.write(CONTENT);
        }
    }

    @Test
    public void aBodyReadableOnceIsSentWithTheBytesItsDigestCovers() throws Exception {
        CombinedSigningTest.TestSigner signer = new CombinedSigningTest.TestSigner(
                ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory());
        Request request = new Request.Builder()
                .url("https://api.example.com/upload")
                .header("Approov-Token", "token")
                .post(new ReadOnceBody())
                .build();
        Request signed = signer.handleInterceptorProcessedRequest(mock(ApproovService.class), request,
                CombinedSigningTest.tokenChanges());

        // the send writes the body after the digest was made
        Buffer sent = new Buffer();
        signed.body().writeTo(sent);
        byte[] sentBytes = sent.readByteArray();
        assertEquals(new String(CONTENT, StandardCharsets.UTF_8), new String(sentBytes, StandardCharsets.UTF_8));
        assertEquals(CONTENT.length, signed.body().contentLength());
        assertEquals(MediaType.get("application/octet-stream"), signed.body().contentType());

        byte[] digest = MessageDigest.getInstance("SHA-256").digest(sentBytes);
        assertEquals("sha-256=:" + java.util.Base64.getEncoder().encodeToString(digest) + ":",
                signed.header("Content-Digest"));
    }

    @Test
    public void aBodyReadableOnceIsSentWhenTheRequestFallsBackToUnsigned() throws Exception {
        // a device without an install key gives no signature, so the request is sent unsigned
        CombinedSigningTest.TestSigner signer = new CombinedSigningTest.TestSigner(
                ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory());
        signer.installSignature = "";
        Request request = new Request.Builder()
                .url("https://api.example.com/upload")
                .header("Approov-Token", "token")
                .post(new ReadOnceBody())
                .build();
        Request sent = signer.handleInterceptorProcessedRequest(mock(ApproovService.class), request,
                CombinedSigningTest.tokenChanges());
        assertNull(sent.header("Signature"));
        assertNull(sent.header("Content-Digest"));

        Buffer written = new Buffer();
        sent.body().writeTo(written);
        assertEquals(new String(CONTENT, StandardCharsets.UTF_8), written.readUtf8());
    }
}
