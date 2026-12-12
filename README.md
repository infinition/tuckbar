<div align="center">

<img src=".github/tuckbar.png" alt="TuckBar" width="160">

# TuckBar

**Ultra-lightweight native macOS menu bar icon folder. Tuck secondary menu bar icons to the left of a clean infinity icon, reveal them with one click, and auto-tuck with zero system permissions and zero background polling.**

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![CI](https://github.com/infinition/tuckbar/actions/workflows/ci.yml/badge.svg)](https://github.com/infinition/tuckbar/actions/workflows/ci.yml)
[![Release](https://github.com/infinition/tuckbar/releases/latest)](https://github.com/infinition/tuckbar/releases)

[English](#english) | [Français](#francais)

</div>

---

<a name="english"></a>

## English

Background utilities quickly clutter the macOS menu bar with icons you rarely need to see at rest. TuckBar solves this in a pure AppKit application that requires zero Accessibility permissions, zero Screen Recording permissions, and zero background polling loops.

A clean infinity (`∞`) icon stays visible in your menu bar and hides every icon placed to its left. Click once to reveal them; click again (or wait for the optional auto-tuck timer) to fold them back away.

<div align="center">
<img src="docs/screenshots/menubar_comparison.png" alt="TuckBar collapsed and expanded menu bar comparison" width="680">
</div>

<p align="center"><i>Collapsed by default (top) and expanded on click with the subtle vertical divider (bottom).</i></p>

### Features

- **One-click hide and reveal**: left-click the single TuckBar icon (`∞`) to tuck or reveal every menu bar icon to its left. Right-click anytime for the native menu.
- **Single-icon notch-aware design**: uses one single `NSStatusItem` whose glyph stays right-aligned while its transparent spacer fills the exact distance to the MacBook notch (`auxiliaryTopRightArea`) or left menu boundary. Drag `∞` anywhere with `Command + drag` without worrying about a second hidden divider.
- **Zero system permissions**: works purely through native AppKit (`NSStatusItem` with `autosaveName` persisted across reboots). Never asks for Screen Recording or Accessibility access.
- **Auto-tuck delay**: configurable one-shot auto-collapse (`Off`, `5 s`, `10 s`, `15 s`, `30 s`) that runs only while expanded and stays completely idle when collapsed.
- **Configurable icon style**: choose Infinity (`∞`), Chevron (`‹` / `›`), or Minimal Dot (`•`).
- **Native integration**: Collapse at launch, Reset icon layout, Launch at Login (`SMAppService`), bilingual English and French interface (`locales/en.json`, `locales/fr.json`), and live self-footprint readout inside the menu.

### Resource Efficiency

| Mechanism | Behavior |
| :--- | :--- |
| **Pure AppKit runtime** | Menu bar items and context menu use native `NSStatusItem` and `NSMenu` with zero SwiftUI views held at rest. |
| **Zero background polling** | No repeating timers at all. Strictly event-driven on mouse clicks; auto-tuck uses a single one-shot work item only while expanded. |
| **Lazy guide popover** | The first-run organization guide releases its `NSHostingController` immediately when closed. |
| **No screen capture pipeline** | Unlike floating-bar managers, TuckBar never captures windows or triggers macOS screen-recording indicators. |

<div align="center">
<img src="docs/screenshots/guide_popover.png" alt="TuckBar organization guide popover" width="340">
</div>

<p align="center"><i>First-run setup guide and quick preferences popover (released from memory immediately on close).</i></p>

### Installation (macOS 14+)

1. Download the latest `TuckBar-x.y.z-macos-arm64.dmg` (or `.zip`) from the [Releases](https://github.com/infinition/tuckbar/releases) page.
2. Drag `TuckBar.app` into `/Applications`.
3. Because open-source release builds are ad-hoc signed without a paid Apple Developer certificate, clear the macOS quarantine attribute once in Terminal:
   ```bash
   xattr -cr /Applications/TuckBar.app
   ```
4. Launch `TuckBar.app`. Hold `Command` (`⌘`) and drag secondary icons to the left of the vertical divider, keep essential icons to the right of `∞`, then click `∞` to tuck them away.

### Build from source

Requires macOS 14+ and Xcode Command Line Tools (`swift` 6+).

```bash
git clone https://github.com/infinition/tuckbar.git
cd tuckbar
swift test
./scripts/build_app.sh --install
open /Applications/TuckBar.app
```

To package a distributable `.dmg`, `.zip`, and SHA-256 checksums:

```bash
./scripts/build_app.sh --dmg
```

### Architecture

- `Sources/TuckBarCore/Models`: persisted settings (`TuckBarSettings`, `SettingsStore`, `ToggleIconStyle`).
- `Sources/TuckBarCore/Engine`: `TuckLayoutPolicy` (separator sizing and self-lockout order guard) and `TuckCoordinator` (state transitions, one-shot auto-collapse, `SMAppService`).
- `Sources/TuckBarCore/UI`: `TuckBarGlyph` (adaptive template icons), `StatusBarController` (dual `NSStatusItem` management and native `NSMenu`), and lazy `GuidePopoverView`.
- `Sources/TuckBarCore/Localization` & `locales/`: externalized `en.json` and `fr.json` tables with unit-tested parity.

### Legal Notice

TuckBar is an independent open-source project licensed under the [MIT License](LICENSE). It is not affiliated with, endorsed by, or sponsored by Apple Inc. macOS is a trademark of Apple Inc.

---

<a name="francais"></a>

## Français

Les utilitaires en arrière-plan encombrent vite la barre des menus macOS avec des icônes rarement utiles au quotidien. TuckBar règle ce problème dans une application AppKit native sans aucune permission Accessibilité, sans Enregistrement d'écran et sans boucle de polling en arrière-plan.

Une icône boucle infinie (`∞`) reste visible dans la barre des menus et masque tout ce qui se trouve à sa gauche. Un clic révèle les icônes ; un second clic (ou le délai de repli automatique optionnel) les replie immédiatement.

### Fonctionnalités

- **Masquage et révélation en un clic** : clic gauche sur l'unique icône TuckBar (`∞`) pour masquer ou révéler toutes les icônes situées à sa gauche. Clic droit à tout moment pour ouvrir le menu natif.
- **Design mono-icône adapté à l'encoche** : repose sur un seul `NSStatusItem` dont le symbole reste aligné à droite pendant que sa zone transparente remplit exactement l'espace jusqu'à l'encoche (`auxiliaryTopRightArea`) ou la limite des menus. Déplacez `∞` où vous voulez avec `Commande + glisser`, sans séparateur secondaire à déplacer.
- **Zéro permission système** : fonctionne uniquement via AppKit natif (`NSStatusItem` avec `autosaveName` mémorisé entre redémarrages). Aucune demande d'Accessibilité ni d'Enregistrement d'écran.
- **Repli automatique réglable** : délai unique configurable (`Désactivé`, `5 s`, `10 s`, `15 s`, `30 s`) actif uniquement lorsque la barre est dépliée, totalement inactif au repos.
- **Style d'icône au choix** : Infini (`∞`), Chevron (`‹` / `›`) ou Point minimal (`•`).
- **Intégration native** : masquage au lancement, réinitialisation de la position, lancement au démarrage (`SMAppService`), interface complète français et anglais (`locales/fr.json`, `locales/en.json`), et empreinte mémoire réelle affichée dans le menu.

### Sobriété et efficacité

| Mécanisme | Comportement |
| :--- | :--- |
| **Exécution AppKit pure** | Barre des menus et menu contextuel natifs (`NSStatusItem` et `NSMenu`), aucune vue SwiftUI conservée au repos. |
| **Zéro polling** | Aucun timer répétitif. Strictement événementiel au clic ; le repli auto utilise un seul délai ponctuel uniquement barre dépliée. |
| **Guide libéré à la fermeture** | Le popover d'aide de premier lancement libère immédiatement son `NSHostingController` dès sa fermeture. |
| **Aucune capture d'écran** | Contrairement aux barres flottantes, TuckBar ne capture jamais l'écran et n'active aucun indicateur système. |

### Installation (macOS 14+)

1. Téléchargez `TuckBar-x.y.z-macos-arm64.dmg` (ou `.zip`) depuis la page [Releases](https://github.com/infinition/tuckbar/releases).
2. Glissez `TuckBar.app` dans `/Applications`.
3. L'application open source étant signée en ad-hoc sans certificat Apple Developer payant, retirez l'attribut de quarantaine macOS une seule fois dans le Terminal :
   ```bash
   xattr -cr /Applications/TuckBar.app
   ```
4. Lancez `TuckBar.app`. Maintenez `Commande` (`⌘`) et glissez les icônes secondaires à gauche du repère vertical, gardez vos icônes essentielles à droite de `∞`, puis cliquez sur `∞` pour les masquer.

### Compiler depuis les sources

```bash
git clone https://github.com/infinition/tuckbar.git
cd tuckbar
swift test
./scripts/build_app.sh --install
open /Applications/TuckBar.app
```

### Mention légale

TuckBar est un projet open source indépendant sous [licence MIT](LICENSE). Il n'est ni affilié, ni approuvé, ni sponsorisé par Apple Inc. macOS est une marque déposée d'Apple Inc.
