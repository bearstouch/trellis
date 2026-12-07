# Privacy: Trellis Mobile

Trellis Mobile, the iPhone and iPad app, lets you follow and answer the terminals and coding agents on your own Mac. It
is made by Bearstouch. This page says what the app does with your information. In short: nothing reaches us.

## What we collect

Nothing. Trellis Mobile has no account, no analytics, no advertising, no crash reporting and no tracking. Bearstouch
runs no server that the app talks to, so we never see your terminals, your agents, your Macs or how you use the app.

## Where your data goes

The app connects only to Macs you paired, and only to Trellis on them:

- **On your network,** directly between the phone and the Mac.
- **Away from home,** over your own [Tailscale](https://tailscale.com) network, if you turned that on. Tailscale carries
  the connection under its own privacy policy, but it can't read what Trellis sends.

Every connection is end-to-end encrypted and tied to the keys made when you paired, so another device on the network
can't read it or pretend to be your Mac.

## What stays on your phone

- **The link key** that identifies this phone to your Macs, and a record of each paired Mac (its name, the addresses it
  sent, when it was last seen). They're kept in the iOS Keychain, on this device only: they aren't synced to iCloud and
  aren't restored from a backup onto another device.
- **One preference:** whether **Require Face ID to send** is on.

Terminal output, what you type and agents' prompts are never saved on the phone. A terminal's screen is held in memory
only while it's open, and it's hidden while Trellis isn't in front, so the app switcher's snapshot never shows it.

To delete what the app keeps, remove each Mac in the app (swipe it, then **Remove**). Removing the last Mac also deletes
the phone's link key.

## Permissions the app asks for

- **Camera:** only to scan the pairing code your Mac shows. Images aren't saved or sent anywhere.
- **Local network:** to find your Mac with Bonjour and connect to it.
- **Face ID:** only if you turn on **Require Face ID to send**. iOS does the check; the app only learns whether it
  passed.

## The demo

**Try the Demo** runs entirely on your phone with sample data. It connects to nothing.

## Changes and contact

If this changes, we'll update this page and the date below. Questions: [mail@bearstouch.com](mailto:mail@bearstouch.com).

Last updated: 30 November 2026.
