# Design

LocalCut Studio is a plain Mac app. The interface stays quiet so that the video
stands out. [PRODUCT.md](PRODUCT.md) gives the principles behind this page.

## Main rules

- Use system colours, materials, controls and text styles. Follow the user's
  appearance, accent colour, contrast and motion settings.
- Add no brand colour, custom font, shadow or decorative blur.
- Use panels with dividers. Do not use cards.
- Use SF Symbols for icons.
- Give each screen at most one prominent button.

## Layout

The window has the media bin, the preview and the inspector at the top, and the
timeline across the bottom. The preview gets the extra space.

- Each panel starts with `EditorPanelHeader`: a title, then buttons, then a
  divider. The right rail has a segmented switch instead: Inspector, Audio,
  Captions, Tools.
- The inspector is a grouped `Form`. Its sections follow the selection.
- The toolbar has the frequent actions. The menu bar has all of them.
- One status line shows background work and errors.
- Use the same name for an action in the toolbar, the menu and the context menu.
- Disable an action that is not available, and give the reason in its tooltip. Do
  not hide it.

## Colour

Colour tokens are in `Theme.swift`. Do not write a fixed grey.

| Use | Colour |
| --- | --- |
| Selection, focus, main controls | The user's accent |
| Preview background | Black in every appearance |
| Empty track, and the ruler above it | System background colours |
| Video clip, audio clip | Blue, green |
| Caption | Indigo |
| Transition | Neutral |
| Beat | Yellow |
| Playhead | Red |
| Warning, limit or temporary state | Orange, never as decoration |

Colour is never the only sign of a state. Add a shape, a border or text.

## Type

Use system text styles, not fixed sizes: `.headline` for panel titles, `.body` for
content and `.caption` for details. Times and numbers that change use
`.monospacedDigit()`. For small secondary numbers, use `.monospacedCaption()`.

## Materials

Surfaces are flat. Only things that float over content have a material:

- Interactive glass for the transport controls.
- Plain glass for the diagnostics panel.
- Thin material for labels on the video, such as the format or safe-zone name.

A count in a panel header is a `.quaternary` capsule.

## Components

- **Icon button:** borderless, with a tooltip and an accessibility label.
- **Slider:** use `LabeledSliderRow`. It joins the label, value and accessibility
  text. Put no form separator below a slider, because it looks like a second
  track.
- **Empty panel:** use `ContentUnavailableView` with a button for the first
  action. For an empty part of a form, use one line of secondary text.
- **Keyframes:** use `KeyframeNavBar`. Previous and Next are enabled only when
  such a keyframe exists.
- **Timeline:** the ruler and the tracks are custom drawing. Clip position and
  width show time.

## Accessibility

Do these checks for each interface change.

**VoiceOver**

- Each icon-only control has an accessibility label. A tooltip does not replace
  it.
- A clip says its name, start and duration. A selected item has the `.isSelected`
  trait.
- A slider says its label and value once. Hide the visible copy from VoiceOver.
- The ruler, the playhead and the clips can be reached and used.
- Status messages are announced.

**Keyboard**

- Every action works without a mouse. The focus is visible and can always leave a
  control.
- Escape closes a sheet. Tab follows the visual order.
- Single-key shortcuts work only while the timeline has the focus, so that they
  do not interrupt typing.

**Display**

- Text can grow. At large sizes the layout changes, and no important text is cut.
- Light, dark and increased contrast are all readable.
- Animation stops when Reduce Motion is on.
