# Support

## Get help

- **Questions, problems and ideas**: open an issue on
  [GitHub](https://github.com/aurimasniekis/swift-pulse-ios-exporter/issues). Search the existing issues first; the bug
  report form asks for the details that help most.
- **Security problems**: please don't open a public issue. Follow the [security policy](/security).
- **Privacy**: the [privacy policy](/privacy) lists everything the app records and where it goes.

When you report a problem, Settings → Diagnostics in the app can export a report with the app version, settings,
capability states and recent delivery results. The server credential and URL query strings are removed from it, but
read it before you share it: it can contain locations.

## Common questions

### Does the developer receive my data?

No. The app sends events only to the endpoint you configure, and Apple Maps lookups go to Apple only if you turn on
reverse geocoding or search for a place. The developer runs no server.

### Do I need Pulse?

No. Pulse is what the app was built for, but any HTTPS server that accepts a JSON `POST` and answers with a `2xx`
works. The [event schema](/docs/event-schema) describes the body.

### Why did location stop updating?

iOS stops relaunching an app for location events after it has been force-quit from the app switcher. Open the app
once and collection resumes. Check also that location access is set to "Always" and that background collection is on.
More in [Background behaviour](/docs/background).

### Why are uploads paused with an authentication error?

A `401` or `403` from the server stops delivery at once instead of retrying, because Pulse bans an IP address after
five failed attempts in ten minutes. Fix the token in Settings → Pulse endpoint and resume. Events stay queued
meanwhile.

### Does it drain the battery?

The adaptive mode lowers accuracy when the phone is stationary, on low battery or hot, and raises it while driving
and charging. Continuous high-accuracy tracking still costs battery; the fixed low-power preset is the lightest.

### Can it write to Apple Health?

No. It only reads the data types you select, once a day.
