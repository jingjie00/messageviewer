# Message Viewer

A native, read-only viewer for WhatsApp export ZIPs. Choose your name when importing to put your messages on the right. Direct chats show the other person’s name with **From [your name]** underneath. Group chats keep the export title. Change your selection under **Chat Options → Choose You**.

Each import keeps a private ZIP copy and a small settings file. The viewer makes no network requests. You can move or remove the original ZIP after import.

## Build

Open [ExportViewer.xcodeproj](ExportViewer.xcodeproj), choose the **ExportViewer** scheme, then run on **My Mac** or an **iPhone Simulator**. The deployment targets are macOS 14 and iOS 17. Xcode resolves the pinned ZIPFoundation dependency at build time. A physical iPhone needs a development signing team.

Run the importer tests with `swift test`. To verify a private sample locally, set `EXPORT_VIEWER_SAMPLE` to its absolute ZIP path. The archive is excluded from the source package and from app resources.

## Local verification

The Apple silicon Release bundle occupies about 2.1 MiB. The 80 MB sample reached a parsed conversation in 0.43 seconds in the importer test, with 7,783 entries and 382 resolved attachments. The initial Mac GUI smoke-test process peaked at 218 MiB of physical footprint across the session, which included import and jump-to-result scrolling. These measurements are from this Mac.

## App icon artwork

The app artwork was created using built-in image generation. The transparent Mac artwork and the opaque iPhone variant are both in the [AppIcon asset set](Config/Assets.xcassets/AppIcon.appiconset).

**Mac revision prompt**

> Use case: precise-object-edit. Update the supplied Message Viewer macOS app icon. Preserve the large white speech bubble, lower-left chat tail, open-top U-shaped tray, overall proportions, and centered rounded-square tile. Replace the upward export arrow with a downward import arrow. Its straight vertical stem starts above and its single arrowhead is below it, pointing directly down into the opening of the tray. Leave a clean visible gap between the arrowhead and the tray base; keep the tray upright. Replace all teal with a contemporary matte indigo-to-violet treatment: the tile shifts from periwinkle #7F77F7 at the upper left to deep indigo #3832A6 at the lower right, while the arrow and tray are solid deep violet. Keep the speech bubble cool off-white. Use simple bold geometry, a restrained soft gradient, and strong readability at 32 pixels. The canvas outside the rounded tile must stay truly transparent with similar margins. No text, extra shapes, gloss, or watermark.

**iPhone adaptation prompt**

> Use case: precise-object-edit. Adapt the supplied indigo-violet Message Viewer icon for iPhone. Keep the same off-white chat bubble with its lower-left tail, and keep the violet downward import arrow pointing into the open top of the tray. Preserve the spacing and keep the mark centered. Extend the matte periwinkle-to-deep-indigo gradient across the entire square, including all four corners. The background must be fully opaque and continuous, with no separate rounded tile, margins, border or shadow. Keep the exact same logo, bold clean edges, and clear readability at small sizes. No text or additional shapes.
