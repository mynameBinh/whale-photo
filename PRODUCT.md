# Product

<!-- impeccable:product-schema 1 -->

## Platform

Cross-platform native app built with Flutter: Windows desktop, Android (APK) and iOS (unsigned IPA). One shared design language, with layouts adapted for desktop and phone.

## Stack

Flutter (Dart) UI + shared C++ image engine via dart:ffi (LibRaw, OpenCV, ONNX Runtime). Recommended in conversation on 2026-12-14; not yet confirmed as final.

## Users

- **Photographers and studios** (weddings, yearbooks, events) on Windows: edit hundreds of RAW photos at once and need consistent colour fast.
- **Everyday users** on phones: retouch portraits and selfies themselves and want a good result with one tap.

## Product Purpose

An automatic photo editor: it normalises the source photo, matches colour to a reference, retouches skin, removes blemishes and objects, and reshapes body and face, so the user only fine-tunes.

## Positioning

Automatic first. AI does most of the work (normalise, colour match, skin, reshape); sliders exist for fine-tuning, not as the main path.

## Operating Context

Desktop: batch editing of RAW sets, presets/LUT library (.xmp, .cube), project save/load, batch export. Phone: one photo at a time, mostly portraits.

## Capabilities and Constraints

Features: source normalisation (auto / grey-point picker, RAW auto-normalise), colour match to a reference photo, presets/LUT (import .xmp/.cube, save look as .cube), crop & rotate, AI skin tone and smoothing (frequency bands, mask add/subtract), blemish removal, body and face reshape, object removal, basic adjustments (WB, tone, presence), before/after compare, batch export with quality settings.

Settings must let the user change theme: Light / Dark / Follow system, plus a set of built-in theme presets.

App name: SERENE.

## Brand Commitments

The user wants a UI distinct from their reference screenshots (a generic dark Lightroom-style panel UI with orange accent). Vietnamese is the UI language.

## Evidence on Hand

No real sample photos, customers, or metrics. Do not invent them.

## Product Principles

1. The photo is the hero; chrome recedes.
2. Auto first, adjust second: AI tools open with their automatic result applied.
3. No forced workflow: tools are peers the user opens in any order (confirmed by the user 2026-12-14). Desktop shows every tool at once; the phone shows one tool at a time.
4. The user's theme choice is respected everywhere, including the photo surround.
