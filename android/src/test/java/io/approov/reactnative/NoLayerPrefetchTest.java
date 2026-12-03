package io.approov.reactnative;

import static org.junit.Assert.assertFalse;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.when;

import android.content.res.AssetManager;

import com.criticalblue.approovsdk.Approov;
import com.facebook.react.bridge.ReactApplicationContext;
import com.facebook.react.modules.network.NetworkingModule;
import com.facebook.react.modules.network.OkHttpClientProvider;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.mockito.MockedStatic;

/**
 * The layer starts no token prefetch of its own, so it has no prefetch method, the init.prefetch
 * property has no effect and setProceedOnNetworkFail is gone. Runs without the mini-SDK.
 */
public class NoLayerPrefetchTest {
    private MockedStatic<Approov> sdk;

    private static Field field(Class<?> cls, String... names) throws NoSuchFieldException {
        for (String name : names) {
            try {
                Field f = cls.getDeclaredField(name);
                f.setAccessible(true);
                return f;
            } catch (NoSuchFieldException ignore) {
                // try the next name
            }
        }
        throw new NoSuchFieldException(cls.getName());
    }

    private static void reset() throws Exception {
        field(ApproovService.class, "isInitialized").set(null, false);
        field(ApproovService.class, "initialConfig").set(null, null);
        field(NetworkingModule.class, "customClientBuilder", "mCustomClientBuilder").set(null, null);
        field(OkHttpClientProvider.class, "factory", "sFactory").set(null, null);
        field(OkHttpClientProvider.class, "client", "sClient").set(null, null);
        ApproovService.setServiceMutator(ApproovServiceMutator.DEFAULT);
    }

    @Before
    public void setUp() throws Exception {
        reset();
        sdk = mockStatic(Approov.class);
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(Collections.emptyMap());
    }

    @After
    public void tearDown() throws Exception {
        sdk.close();
        reset();
    }

    @Test
    public void nativeModuleHasNoPrefetchOrProceedOnNetworkFail() {
        Set<String> removed = new HashSet<>(Arrays.asList("prefetch", "setProceedOnNetworkFail",
                "isProceedOnNetworkFail"));
        for (Method method : ApproovService.class.getDeclaredMethods())
            assertFalse(method.getName(), removed.contains(method.getName()));
    }

    @Test
    public void initPrefetchPropertyStartsNoFetch() throws Exception {
        ReactApplicationContext context = mock(ReactApplicationContext.class);
        AssetManager assets = mock(AssetManager.class);
        when(context.getAssets()).thenReturn(assets);
        when(assets.open(anyString())).thenAnswer(invocation -> {
            String name = invocation.getArgument(0);
            if (name.equals("approov.config"))
                return new ByteArrayInputStream("#config\n".getBytes(StandardCharsets.UTF_8));
            if (name.equals("approov.props"))
                return new ByteArrayInputStream("init.prefetch=true\n".getBytes(StandardCharsets.UTF_8));
            throw new IOException("missing " + name);
        });

        new ApproovService(context);

        sdk.verify(() -> Approov.fetchApproovToken(any(), anyString()), never());
        sdk.verify(() -> Approov.fetchApproovTokenAndWait(anyString()), never());
    }
}
