<div align="center">

<img src=".github/tuckbar.png" alt="TuckBar" width="160">

# TuckBar

**Ultra-lightweight native macOS menu bar icon folder. Tuck secondary icons to the left of a single clean icon, reveal them in place with one click, and auto-tuck with zero background polling.**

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

Background utilities quickly clutter the macOS menu bar with icons you rarely need to see at rest. TuckBar keeps a single clean icon (`∞`, chevron, or dot) in your menu bar that tucks away every icon placed to its left, then reveals them right in place on click.

On **macOS 27+**, TuckBar uses the system's native per-app menu bar visibility switch instead of wide invisible spacers. That avoids blank menu bar gaps, prevents macOS 27's native `«` overflow button from appearing, and keeps revealed icons on the right side of the MacBook notch. On **macOS 14 to 26**, it automatically falls back to a notch-aware single-item spacer with zero permissions required.

<div align="center">
<img src="docs/screenshots/menubar_comparison.png" alt="TuckBar collapsed and expanded menu bar comparison" width="680">
</div>

<p align="center"><i>Collapsed by default (top) and expanded in place on click (bottom).</i></p>

### Features

- **One-click hide and reveal**: left-click the TuckBar icon to tuck or reveal icons to its left. Right-click (or Control/Option-click) anytime for the native menu.
- **macOS 27 native hiding**: uses Control Center's per-app menu bar toggle (`Full Disk Access`) paired with on-demand `Accessibility` scanning to detect icons placed to the left of TuckBar. Zero blank gaps, zero duplicate `«` chevrons, zero icons jumping across the notch.
- **Crash-safe recovery journal**: records only the apps TuckBar hides and restores them automatically on expand, quit (`applicationWillTerminate`, `SIGINT`, `SIGTERM`), or next launch. Apps manually disabled in System Settings are never altered.
- **Per-app menu overrides**: inspect or toggle any tracked third-party app directly from the right-click **Tucked apps** submenu.
- **Auto-tuck delay**: configurable one-shot auto-collapse (`Off`, `5 s`, `10 s`, `15 s`, `30 s`) active only while expanded and idle at rest (`0.0%` CPU).
- **Configurable icon style**: choose Infinity (`∞`), Chevron (`‹` / `›`), or Minimal Dot (`•`).
- **Native integration**: Collapse at launch, Reset icon position, Launch at Login (`SMAppService`), bilingual English and French interface (`locales/en.json`, `locales/fr.json`), and live memory footprint readout inside the menu.

### Resource Efficiency

| Mechanism | Behavior |
| :--- | :--- |
| **Pure AppKit runtime** | Status bar button and context menu use native `NSStatusBarButton` and `NSMenu` with zero SwiftUI views held at rest. |
| **Zero background polling** | No background loops or timers at rest. Accessibility scans run strictly on demand when collapsing; auto-tuck schedules a single one-shot work item only while expanded. |
| **Lazy setup popover** | The setup and permissions popover releases its `NSHostingController` immediately when closed. |
| **No screen capture pipeline** | TuckBar never records the screen or triggers macOS screen-recording indicators. |

<div align="center">
<img src="docs/screenshots/guide_popover.png" alt="TuckBar setup and permissions popover" width="350">
</div>

<p align="center"><i>Setup guide, live macOS 27 permission status, and quick preferences popover.</i></p>

### Installation (macOS 14+)

1. Download the latest `TuckBar-x.y.z-macos-arm64.dmg` (or `.zip`) from the [Releases](https://github.com/infinition/tuckbar/releases) page.
2. Drag `TuckBar.app` into `/Applications`.
3. Because open-source release builds are ad-hoc signed without a paid Apple Developer certificate, clear the macOS quarantine attribute once in Terminal:
   ```bash
   xattr -cr /Applications/TuckBar.app
   ```
4. Launch `TuckBar.app`.
5. On **macOS 27+**, follow the setup popover to grant **Full Disk Access** (required for native per-app hiding, then relaunch TuckBar) and **Accessibility** (recommended to auto-detect icons to the left of TuckBar).
6. If macOS permissions ever become stale after updating an ad-hoc build, reset them cleanly and re-grant:
   ```bash
   tccutil reset Accessibility com.infinition.TuckBar
   tccutil reset SystemPolicyAllFiles com.infinition.TuckBar
   ```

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
- `Sources/TuckBarCore/Engine`: `TrackedAppsCodec` (pure binary plist codec and `HiddenAppsJournal`), `MenuBarVisibilityBridge` (macOS 27 native visibility bridge and concurrent on-demand AX scanner), `TuckLayoutPolicy` (macOS 14 to 26 spacer sizing), and `TuckCoordinator` (state machine, signal-safe cleanup, one-shot auto-collapse, `SMAppService`).
- `Sources/TuckBarCore/UI`: `TuckBarGlyph` (template icons), `StatusBarController` (native `NSStatusBarButton` and `NSMenu`), and lazy `GuidePopoverView`.
- `Sources/TuckBarCore/Localization` & `locales/`: externalized `en.json` and `fr.json` tables with unit-tested parity.

### Legal Notice

TuckBar is an independent open-source project licensed under the [MIT License](LICENSE). It is not affiliated with, endorsed by, or sponsored by Apple Inc. macOS is a trademark of Apple Inc.

---

<a name="francais"></a>

## Français

Les utilitaires en arrière-plan encombrent vite la barre des menus macOS avec des icônes rarement utiles au quotidien. TuckBar garde une seule icône sobre (`∞`, chevron ou point) dans la barre des menus pour masquer toutes les icônes placées à sa gauche et les révéler sur place en un clic.

Sur **macOS 27+**, TuckBar utilise l'interrupteur natif par application du système au lieu d'un espaceur invisible. Cela élimine tout espace vide, évite l'apparition du double chevron système `«`, et garde les icônes révélées à droite de l'encoche. Sur **macOS 14 à 26**, l'application bascule automatiquement sur un espaceur mono-icône adapté à l'encoche, sans aucune permission.

### Fonctionnalités

- **Masquage et révélation en un clic** : clic gauche sur l'icône TuckBar pour masquer ou révéler les icônes situées à sa gauche. Clic droit (ou Contrôle/Option-clic) à tout moment pour ouvrir le menu natif.
- **Masquage natif macOS 27** : utilise l'interrupteur par app du Centre de contrôle (`Accès complet au disque`) associé à un scan `Accessibilité` à la demande pour détecter les icônes à gauche de TuckBar. Aucun espace vide, aucun double chevron `«`, aucun saut de l'autre côté de l'encoche.
- **Journal de restauration sûr** : enregistre uniquement les apps masquées par TuckBar et les rétablit automatiquement au dépliage, à la fermeture (`applicationWillTerminate`, `SIGINT`, `SIGTERM`) ou au lancement suivant. Les apps désactivées manuellement dans Réglages Système ne sont jamais modifiées.
- **Contrôle par app dans le menu** : visualisez ou basculez chaque app tierce directement depuis le sous-menu **Apps masquées** au clic droit.
- **Repli automatique réglable** : délai unique configurable (`Désactivé`, `5 s`, `10 s`, `15 s`, `30 s`) actif uniquement lorsque la barre est dépliée, totalement inactif au repos (`0,0 %` CPU).
- **Style d'icône au choix** : Infini (`∞`), Chevron (`‹` / `›`) ou Point minimal (`•`).
- **Intégration native** : masquage au lancement, réinitialisation de la position, lancement au démarrage (`SMAppService`), interface complète français et anglais (`locales/fr.json`, `locales/en.json`), et empreinte mémoire réelle affichée dans le menu.

### Sobriété et efficacité

| Mécanisme | Comportement |
| :--- | :--- |
| **Exécution AppKit pure** | Bouton de barre des menus et menu contextuel natifs (`NSStatusBarButton` et `NSMenu`), aucune vue SwiftUI conservée au repos. |
| **Zéro polling** | Aucune boucle ni timer au repos. Le scan Accessibilité s'exécute uniquement à la demande lors du masquage ; le repli auto utilise un seul délai ponctuel uniquement barre dépliée. |
| **Guide libéré à la fermeture** | Le popover de configuration libère immédiatement son `NSHostingController` dès sa fermeture. |
| **Aucune capture d'écran** | TuckBar ne capture jamais l'écran et n'active aucun indicateur système d'enregistrement. |

### Installation (macOS 14+)

1. Téléchargez `TuckBar-x.y.z-macos-arm64.dmg` (ou `.zip`) depuis la page [Releases](https://github.com/infinition/tuckbar/releases).
2. Glissez `TuckBar.app` dans `/Applications`.
3. L'application open source étant signée en ad-hoc sans certificat Apple Developer payant, retirez l'attribut de quarantaine macOS une seule fois dans le Terminal :
   ```bash
   xattr -cr /Applications/TuckBar.app
   ```
4. Lancez `TuckBar.app`.
5. Sur **macOS 27+**, utilisez le popover de configuration pour accorder **Accès complet au disque** (requis pour le masquage natif par app, puis relancez TuckBar) et **Accessibilité** (recommandé pour détecter automatiquement les icônes à gauche de TuckBar).
6. Si les permissions macOS se désynchronisent après une mise à jour d'un build ad-hoc, réinitialisez-les proprement puis réaccordez-les :
   ```bash
   tccutil reset Accessibility com.infinition.TuckBar
   tccutil reset SystemPolicyAllFiles com.infinition.TuckBar
   ```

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
