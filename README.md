# Speak for OpenAI Skydive

Speak is a floating macOS widget that reads text aloud using built-in Mac voices. Skydive can use it through the same keyboard shortcuts you can.

<img src="speak.png" width="220" alt="Speak widget showing a white waveform during speech">

Open `Speak.xcodeproj` in Xcode and run the Speak target on macOS 13 or later.

- **Control + Option + Command + S** focuses the widget and selects the previous reply. Type or paste to replace it.
- **Command + Return** reads the text aloud.
- **Escape** stops speech while Speak has focus.

The widget shows a character count while you type. The text stays hidden on screen and remains in memory for reuse.
