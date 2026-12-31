---
layout: home
title: Pulse Exporter
titleTemplate: Telemetry to your own server

hero:
  name: Pulse Exporter
  text: Your iPhone's telemetry, delivered to your own server
  tagline: Location, motion, Apple Health summaries and device state, queued on the device and sent one event at a time to the endpoint you choose. No cloud in between, no account, no analytics.
  image:
    src: /icon.png
    alt: Pulse Exporter icon
  actions:
    - theme: brand
      text: Get started
      link: /getting-started
    - theme: alt
      text: View on GitHub
      link: https://github.com/aurimasniekis/swift-pulse-ios-exporter

features:
  - icon: 📍
    title: Location and geozones
    details: Fixes with accuracy, altitude, speed and course, visits, and up to 20 zones you place anywhere on the map. Entering or leaving a zone is an event.
  - icon: 🚶
    title: Motion and Health
    details: Walking, running, cycling and driving, today's steps and distance, and an optional daily summary of the Apple Health data you pick. Health is read-only.
  - icon: 🔋
    title: Device state
    details: Battery and charging, Low Power Mode, thermal state, network changes, the current Wi-Fi network, app lifecycle and heartbeats.
  - icon: 📦
    title: Durable queue
    details: Every event is stored on the device first and survives relaunches, restarts and days offline. Nothing is evicted silently.
  - icon: 🔁
    title: Reliable delivery
    details: One request at a time, oldest first, with retries, backoff, Retry-After and an idempotency key. Authentication errors stop delivery instead of retrying.
  - icon: 🔍
    title: Nothing hidden
    details: Open any event to see the exact JSON that was sent, its headers and every delivery attempt. The app is open source under Apache 2.0.
---

<div class="screens">
  <figure><img src="/images/dashboard.png" alt="Dashboard with collection status, delivery status and the last location fix"><figcaption>Dashboard</figcaption></figure>
  <figure><img src="/images/map.png" alt="Map with the recorded trail"><figcaption>Map and trail</figcaption></figure>
  <figure><img src="/images/zone-editor.png" alt="Placing a geozone on the map"><figcaption>Geozones</figcaption></figure>
  <figure><img src="/images/events.png" alt="Event counters and recent delivery attempts"><figcaption>Delivery</figcaption></figure>
  <figure><img src="/images/event-detail.png" alt="An event's headers and exact JSON body"><figcaption>Event inspector</figcaption></figure>
</div>

## Built for Pulse, works with any HTTPS endpoint

Pulse Exporter was made for [Pulse](https://github.com/aurimasniekis/go-pulse), a self-hosted event bus on NATS
JetStream, but it sends ordinary JSON over `POST` with one header of your choice for authentication. Any server that
answers with a `2xx` works.

```json
{
  "schema": "pulse-ios-exporter/event",
  "type": "location.sample",
  "occurred_at": "2026-12-16T09:41:12.120357Z",
  "data": { "latitude": 54.68720, "longitude": 25.27970, "horizontal_accuracy_m": 6 }
}
```

Every event type and field is described in the [event schema](/docs/event-schema).

## Private by design

Your data goes only to the endpoint you enter. The developer runs no server and receives nothing. There are no
third-party SDKs, analytics or crash reporters, and the server credential stays in the Keychain. Read the
[privacy policy](/privacy).

<style>
.screens {
  display: flex;
  gap: 16px;
  max-width: 100%;
  min-width: 0;
  overflow-x: auto;
  margin-top: 48px;
  padding: 8px 4px 24px;
  scroll-snap-type: x mandatory;
}
.screens figure {
  flex: 0 0 200px;
  margin: 0;
  scroll-snap-align: start;
  text-align: center;
}
.screens img {
  width: 200px;
  border-radius: 24px;
  box-shadow: 0 8px 24px rgba(0, 0, 0, 0.12);
}
.screens figcaption {
  margin-top: 8px;
  font-size: 14px;
  color: var(--vp-c-text-2);
}
.vp-doc h2 {
  border-top: none;
}
</style>
