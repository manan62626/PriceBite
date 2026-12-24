import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_to_text.dart';
import '../theme/app_theme.dart';

/// Shared speech-to-text helper + button used by both Home restaurant search
/// and Select Location search bars.
class VoiceSearchButton extends StatefulWidget {
  final TextEditingController controller;
  final void Function(String text, {required bool isFinal}) onTranscript;
  final String tooltip;

  const VoiceSearchButton({
    super.key,
    required this.controller,
    required this.onTranscript,
    this.tooltip = 'Voice search',
  });

  @override
  State<VoiceSearchButton> createState() => _VoiceSearchButtonState();
}

class _VoiceSearchButtonState extends State<VoiceSearchButton> {
  static final SpeechToText _speech = SpeechToText();
  static bool _initialized = false;
  static String? _preferredLocaleId;

  bool _isListening = false;

  @override
  void dispose() {
    if (_isListening) {
      _speech.stop();
    }
    super.dispose();
  }

  Future<bool> _ensureInitialized() async {
    if (_initialized) return true;
    try {
      final ok = await _speech.initialize(
        onStatus: (status) {
          if (!mounted) return;
          if (status == 'done' || status == 'notListening') {
            if (_isListening) setState(() => _isListening = false);
          }
        },
        onError: (err) {
          if (!mounted) return;
          setState(() => _isListening = false);
          if (err.errorMsg != 'error_speech_timeout' && err.errorMsg != 'error_no_match') {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text('Voice input unavailable (${err.errorMsg})'),
                  duration: const Duration(seconds: 2),
                  behavior: SnackBarBehavior.floating,
                ),
              );
          }
        },
      );
      _initialized = ok;
      if (ok && _preferredLocaleId == null) {
        try {
          final locales = await _speech.locales();
          for (final l in locales) {
            if (l.localeId.toLowerCase() == 'en_in') {
              _preferredLocaleId = l.localeId;
              break;
            }
          }
          _preferredLocaleId ??= locales
              .cast<LocaleName?>()
              .firstWhere((l) => l!.localeId.toLowerCase().startsWith('en'), orElse: () => null)
              ?.localeId;
        } catch (_) {}
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  Future<void> _toggleListen() async {
    HapticFeedback.selectionClick();
    if (_isListening || _speech.isListening) {
      await _speech.stop();
      if (mounted) setState(() => _isListening = false);
      return;
    }

    final ok = await _ensureInitialized();
    if (!ok) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Enable Microphone permission & Google Speech Services to use voice search.'),
              duration: Duration(seconds: 3),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
      return;
    }

    if (!mounted) return;
    setState(() => _isListening = true);

    await _speech.listen(
      listenOptions: SpeechListenOptions(
        localeId: _preferredLocaleId,
        listenMode: ListenMode.search,
        partialResults: true,
        cancelOnError: true,
        listenFor: const Duration(seconds: 15),
        pauseFor: const Duration(seconds: 3),
      ),
      onResult: (result) {
        if (!mounted) return;
        final words = result.recognizedWords.trim();
        if (words.isNotEmpty) {
          widget.controller.value = TextEditingValue(
            text: words,
            selection: TextSelection.collapsed(offset: words.length),
          );
          widget.onTranscript(words, isFinal: result.finalResult);
        }
        if (result.finalResult && mounted) {
          setState(() => _isListening = false);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: _isListening ? 'Listening... tap to stop' : widget.tooltip,
      onPressed: _toggleListen,
      icon: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: EdgeInsets.all(_isListening ? 6 : 2),
        decoration: BoxDecoration(
          color: _isListening
              ? Colors.redAccent.withValues(alpha: 0.16)
              : Colors.transparent,
          shape: BoxShape.circle,
        ),
        child: Icon(
          _isListening ? Icons.mic_rounded : Icons.mic_none_rounded,
          size: 20,
          color: _isListening ? Colors.redAccent : AppTheme.cheapestGreen,
        ),
      ),
    );
  }
}
