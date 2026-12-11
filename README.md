# Night Owl

Menu bar app for macOS: blacks out every screen and turns off the keyboard backlight while the Mac keeps working. Your wake key (default Esc) brings them back; the mouse does nothing.

While black, clicks land on the black cover and the cursor is frozen mid-screen, so hot corners can't fire. Trackpad swipe gestures are handled by macOS and are not blocked.

The keyboard backlight uses a private macOS class (`KeyboardBrightnessClient`). Its old level and auto-brightness setting are restored on wake, after a crash or force quit, or on the next launch after a power-off.

Logitech keyboards with a backlight (tested model: MX Keys Mini) are switched off too, when connected through a Bolt or Unifying USB receiver. Direct Bluetooth is not supported.

    ./build.sh
    open "build/Night Owl.app"

Stuck on black? Press Cmd-Option-Esc to open Force Quit, or hold the power button as a last resort.

The built-in screen is covered in black. External monitors are disconnected in software so they go into standby, and reconnected on wake. This uses a private macOS call (`SLSConfigureDisplayEnabled`); if an update removes it, monitors are just covered in black. With the lid closed, monitors are also only covered.

Test run that restores itself and quits: `open -n --env NIGHTOWL_TEST_SECONDS=12 "build/Night Owl.app"`

## Avid S1

Night Owl can't put an Avid S1 to sleep: Avid gives apps no "sleep now" command. Let the S1 dim itself instead. In EuControl, open Settings, find **OLED Screen Saver Time** and set it short. Once you stop touching the surface, its screens dim. Button LEDs may stay lit.

## Updates and crash reports

Night Owl checks the latest GitHub release of `jdogbaz19/night-owl` at launch and once a day. It tells you once about each new version, and never during a blackout. The menu's **Check for Updates…** always answers. To release: raise `VERSION` in `build.sh`, run it, and publish a GitHub release tagged `v<VERSION>` with the zip or pkg attached.

macOS saves crash reports itself. After a crash, the next launch asks whether to email the newest Night Owl report. Nothing is sent without you seeing the email first.
