# Approov Service for React Native

![React Native](https://img.shields.io/badge/React%20Native-0.76%2B-61DAFB?logo=react&logoColor=white)
![Android](https://img.shields.io/badge/Android-minSdk%2025-3DDC84?logo=android&logoColor=white)
![iOS](https://img.shields.io/badge/iOS-12.0%2B-000000?logo=apple&logoColor=white)
![npm](https://img.shields.io/npm/v/%40approov%2Fapproov-service-react-native?logo=npm&color=CB3837)
![Approov SDK](https://img.shields.io/badge/Approov%20SDK-3.7.0-0055CC)
![Message Signing](https://img.shields.io/badge/Message%20Signing-RFC%209421-6A1B9A)
![CI](https://github.com/approov/approov-service-react-native/actions/workflows/build_and_test.yml/badge.svg)

A wrapper for the [Approov SDK](https://github.com/approov/approov-ios-sdk) to enable easy integration when using [`React Native`](https://reactnative.dev/) for making the API calls that you wish to protect with Approov using `fetch()` or similar. In order to use this you will need a trial or paid [Approov](https://www.approov.io) account.

## Table of Contents

- [Adding the Approov Dependency](#adding-the-approov-dependency)
- [Manifest / Project Changes](#manifest--project-changes)
- [Initializing Approov](#initializing-approov)
- [Using Approov](#using-approov)
- [Checking It Works](#checking-it-works)
- [Next Steps](#next-steps)

## Adding the Approov Dependency

Add the Approov service layer to your existing app with:

```shell
npm install @approov/approov-service-react-native
```

If you experience an error related to peer dependencies, append `--force` to install with your particular React Native version. The plugin supports version 0.76 or above.

For Expo projects use:

```shell
expo install @approov/approov-service-react-native
```

## Manifest / Project Changes

On Android, the Approov SDK is in the Approov Maven repository, `https://maven.approov.io`, not on Maven Central. The package adds this repository to the Gradle build of your app. If your `settings.gradle` file sets `repositoriesMode`, add the repository there yourself.

If your iOS app uses React Native's Swift Package Manager support (React Native 0.88 or later) instead of CocoaPods, it gets the Approov iOS SDK automatically. This needs iOS 15 or later and Swift 6.0 or later. With CocoaPods, the minimum is iOS 12. Skip the Podfile and config plugin changes below.

With CocoaPods you must install [pod](https://cocoapods.org/) dependencies. The package needs the Approov iOS SDK 3.7.0, which is not on the CocoaPods trunk. Add this line to your app target in `ios/Podfile`:

```ruby
pod 'approov-ios-sdk', :git => 'https://github.com/approov/approov-ios-sdk.git', :tag => '3.7.0'
```

Then change to the `ios` directory and run:

```shell
pod install
```

Do not worry if this generates warnings about duplicate UUIDs.

Expo makes `ios/Podfile` again on each `expo prebuild`, which removes the line above. In an Expo app, add this config plugin to your app, for example as `plugins/withApproovPod.js`. It adds the line to the app target of the Podfile. The package does not depend on Expo, so the plugin is part of your app.

```javascript
const fs = require('fs');
const path = require('path');
const { withDangerousMod } = require('expo/config-plugins');

const APPROOV_POD = "pod 'approov-ios-sdk', :git => 'https://github.com/approov/approov-ios-sdk.git', :tag => '3.7.0'";

module.exports = function withApproovPod(config) {
  return withDangerousMod(config, ['ios', async (config) => {
    const podfile = path.join(config.modRequest.platformProjectRoot, 'Podfile');
    const contents = fs.readFileSync(podfile, 'utf8');
    if (!contents.includes("pod 'approov-ios-sdk'")) {
      fs.writeFileSync(podfile, contents.replace(/(target '[^']+' do\n)/, `$1  ${APPROOV_POD}\n`));
    }
    return config;
  }]);
};
```

Then add the plugin to `app.json`:

```json
{
  "expo": {
    "plugins": ["./plugins/withApproovPod"]
  }
}
```

For Android, if the manifest merge reports a conflict on `application@label`, add `tools:replace="android:label"` to your `<application>` element. The `tools` prefix needs `xmlns:tools="http://schemas.android.com/tools"` on the `<manifest>` element.

## Initializing Approov

Import the service layer:

```javascript
import { ApproovProvider, ApproovService } from '@approov/approov-service-react-native';
```

**You MUST await successful completion of `ApproovService.initialize(config)` with your valid Approov configuration before making any protected request.** Gate every protected request path, including background tasks and startup effects, on that completion. Android and iOS no longer wait for initialization inside their request interceptors; a request sent before initialization can proceed unprotected. If initialization fails, keep protected requests blocked. Do not rely on a startup delay or polling `isInitialized()` as a substitute for awaiting the initialization promise.

Initialize explicitly during startup and keep a correlation id in your app logs:

```javascript
const approovSessionId = global.crypto?.randomUUID?.() || `${Date.now()}-${Math.random()}`;

async function initializeApproov() {
  try {
    await ApproovService.initialize('<enter-your-config-string-here>');

    const enabled = await ApproovService.isApproovEnabled();
    if (enabled) {
      const deviceId = await ApproovService.getDeviceID();
      console.log('Approov initialized', { approovSessionId, deviceId });
    } else {
      throw new Error('Approov protection is not enabled');
    }
  } catch (error) {
    console.error('Approov initialization failed; protected requests remain blocked', {
      approovSessionId,
      error,
    });
    throw error;
  }
}

async function startProtectedRequests() {
  await initializeApproov();
  // Start protected requests only after the await above succeeds.
}
```

If you prefer component-wrapped startup, wrap your application with `ApproovProvider`. The same initialization requirement applies: protected requests must remain blocked until initialization completes successfully, including requests started outside the provider's children. Initialization resets the token, binding and substitution headers, exclusion regexes and any service mutator, so apply those in `onInitialized`, which runs after each successful initialization and before `approovReady` becomes true. `onInit` runs *before* initialization, so anything it sets from that list is lost. See [Configuration Is Reset By Initialization](ADVANCED.md#configuration-is-reset-by-initialization):

```javascript
const approovConfiguration = () => {
  ApproovService.setBindingHeader('Authorization');
};

return (
  <ApproovProvider config="<enter-your-config-string-here>" onInitialized={approovConfiguration}>
    <View>
      <Button onPress={callAPI} title="Press Me!" />
    </View>
  </ApproovProvider>
);
```

The config string is provided in your Approov onboarding email.

## Using Approov

On Android, token processing uses an application interceptor and certificate pinning uses a network interceptor. Clients share the service's pin state: initialization loads pins before its promise resolves, and SDK configuration updates refresh that state for existing clients. Creating clients does not fetch pins. The initial SDK pin fetch can still block initialization. Approov pins replace the client's built-in pinning policy; customer pins are not merged. Every HTTPS network exchange checks the current pins against the certificate chain the trust manager verified, including exchanges on reused connections; these checks do not fetch pins from the SDK.

Once initialization succeeds, network requests may have Approov tokens, message signatures, dynamic pinning, or secure substitutions applied. Initially you will not have set which API domains to protect, so requests are unchanged, but the service will contact the Approov cloud and log `UNKNOWN_URL` (Android) or `unknown URL` (iOS).

A backend can check the install signature only when the Approov token carries the install public key. Turn this on for your account with `approov policy -setInstallPubKey on` (see [installation message signing](https://docs.approov.io/operations/message-signing/installation/)).

**WebSockets are not supported.** A WebSocket connection, including GraphQL subscriptions carried over one, is passed through without an Approov token, secure string substitution or message signature, and Approov does not pin it. Protect only HTTPS requests with Approov; GraphQL queries and mutations sent over HTTPS are protected like any other request. See [ADVANCED.md](ADVANCED.md#websockets-are-not-supported).

Support is provided for the [rn-fetch-blob](https://github.com/joltup/rn-fetch-blob) networking stack through the [@approov/rn-fetch-blob](https://www.npmjs.com/package/@approov/rn-fetch-blob) fork:

```shell
npm uninstall rn-fetch-blob
npm install @approov/rn-fetch-blob
```

## Checking It Works

You may use the `ApproovMonitor` component, also imported from `@approov/approov-service-react-native`, inside `ApproovProvider`. This outputs console logging on the state of Approov initialization.

During initial rollout and whenever you add observability SDKs, capture `ApproovService.getPinningDiagnostics()` metadata in your app logging:

- **Android:** fetch the metadata immediately before the first protected request and verify `isInterceptorPresent` and `isPinnerPresent`. If either is `false`, call `ApproovService.updateClientFactory(true)` before proceeding.
- **iOS:** fetch the metadata immediately after the first protected request and inspect `sessionsWithoutPinning` and `unpinnedSessions`. This helps detect delegate conflicts, skipped sessions, and missing pinning verification early in development and staging.

On Android, use [`logcat`](https://developer.android.com/studio/command-line/logcat) and filter with `adb logcat | grep ApproovService`. On iOS, use the [Console](https://support.apple.com/en-gb/guide/console/welcome/mac) app for a connected simulator or device and search for `ApproovService`.

Your Approov onboarding email should contain a link to [Live Metrics Graphs](https://approov.io/docs/latest/approov-usage-documentation/#metrics-graphs). After you run your app with Approov integration you should see results in live metrics within a minute or so.

## Next Steps

- Read [ARCHITECTURE.md](ARCHITECTURE.md) for the service layer's network interception design on iOS and Android, race conditions, interference from third-party SDKs, and the `fetchWithApproov` alternative.
- Read [ADVANCED.md](ADVANCED.md) for detailed instructions on message signing, token binding, custom network mutators, API protection, and secrets protection.
- Read [REFERENCE.md](REFERENCE.md) for the complete React Native `ApproovService` interface.
- Read [TROUBLESHOOTING.md](TROUBLESHOOTING.md) for platform-specific setup and runtime diagnostics.
- See the [Quickstart](https://github.com/approov/quickstart-react-native) sample application for a working integration.
