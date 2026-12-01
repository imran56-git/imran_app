import 'dart:async';
import 'package:flutter/foundation.dart';
import '../utils/ai_cooldown_manager.dart';
import 'fallback_ai_service.dart';
import 'gemini_service.dart';

enum AppLanguage { en, bn, hi }

class AiCoordinatorService {
  static final AiCoordinatorService _instance =
      AiCoordinatorService._internal();
  factory AiCoordinatorService() => _instance;
  AiCoordinatorService._internal();

  final GeminiService _geminiService = GeminiService();
  final FallbackAiService _fallbackService = FallbackAiService();
  final AiCooldownManager _cooldownManager = AiCooldownManager();

  AppLanguage detectLanguage(String text) {
    if (RegExp(r'[\u0980-\u09FF]').hasMatch(text)) {
      return AppLanguage.bn;
    } else if (RegExp(r'[\u0900-\u097F]').hasMatch(text)) {
      return AppLanguage.hi;
    }
    return AppLanguage.en;
  }

  String getFallbackNoticeText(AppLanguage lang) {
    switch (lang) {
      case AppLanguage.bn:
        return 'FYBTT ব্যাকআপ এআই সক্রিয় হচ্ছে...';
      case AppLanguage.hi:
        return 'FYBTT बैकअप एआई सक्रिय हो रहा है...';
      case AppLanguage.en:
        return 'Activating FYBTT backup AI...';
    }
  }

  String _getBusyMessage(AppLanguage lang, String waitTime) {
    switch (lang) {
      case AppLanguage.bn:
        return 'সার্ভার সাময়িক ব্যস্ত। অনুগ্রহ করে $waitTime অপেক্ষা করুন।';
      case AppLanguage.hi:
        return 'सर्वर अभी व्यस्त है। कृपया $waitTime प्रतीक्षा करें।';
      case AppLanguage.en:
        return 'Server is temporarily busy. Please wait $waitTime.';
    }
  }

  String _getQuotaExceededMessage(AppLanguage lang, String waitTime) {
    switch (lang) {
      case AppLanguage.bn:
        return 'দৈনিক ফ্রি কোটা শেষ হয়ে গেছে। অনুগ্রহ করে $waitTime পর আবার চেষ্টা করুন।';
      case AppLanguage.hi:
        return 'दैनिक फ्री कोटा समाप्त हो गया है। कृपया $waitTime बाद पुनः प्रयास करें।';
      case AppLanguage.en:
        return 'Daily free quota exceeded. Please try again after $waitTime.';
    }
  }

  String _getGeneralErrorMessage(AppLanguage lang) {
    switch (lang) {
      case AppLanguage.bn:
        return '⚠️ সার্ভারের সাথে সংযোগ বিচ্ছিন্ন হয়েছে। অনুগ্রহ করে ইন্টারনেট চেক করে আবার প্রশ্ন করুন।';
      case AppLanguage.hi:
        return '⚠️ सर्वर कनेक्शन में समस्या आई। कृपया पुनः प्रयास करें।';
      case AppLanguage.en:
        return '⚠️ Unable to connect to servers. Please try again in a moment.';
    }
  }

  bool _isQuotaError(dynamic error) {
    final str = error.toString().toLowerCase();
    return str.contains('429') ||
        str.contains('quota') ||
        str.contains('resourceexhausted') ||
        str.contains('resource_exhausted') ||
        str.contains('daily limit') ||
        str.contains('rate limit') ||
        str.contains('rate_limit') ||
        str.contains('exceeded your current quota');
  }

  Stream<String> sendMessageStream(
    String prompt, {
    String? systemPrompt,
    void Function(bool isFallbackActive)? onFallbackStatus,
  }) async* {
    final lang = detectLanguage(prompt);

    if (_cooldownManager.isInCooldown) {
      final waitTime = _cooldownManager.formattedRemainingTime;
      yield _getBusyMessage(lang, waitTime);
      return;
    }

    bool geminiEmittedAny = false;
    Object? primaryErr;

    try {
      final stream = _geminiService.generateContentStream(
        prompt,
        systemPrompt: systemPrompt,
      );
      await for (final chunk in stream) {
        if (chunk.isNotEmpty) {
          geminiEmittedAny = true;
          yield chunk;
        }
      }
      if (geminiEmittedAny) {
        return;
      }
    } catch (geminiError) {
      primaryErr = geminiError;
      debugPrint('Primary Gemini stream failed: $geminiError');
      if (geminiEmittedAny) return;
    }

    onFallbackStatus?.call(true);
    bool fallbackEmittedAny = false;
    Object? fallbackErr;

    try {
      final fallbackStream = _fallbackService.generateContentStream(
        prompt,
        systemPrompt: systemPrompt,
      );
      await for (final chunk in fallbackStream) {
        if (chunk.isNotEmpty) {
          fallbackEmittedAny = true;
          onFallbackStatus?.call(false);
          yield chunk;
        }
      }
      if (fallbackEmittedAny) {
        return;
      }
    } catch (error) {
      fallbackErr = error;
      debugPrint('FallbackAiService stream failed: $error');
      if (fallbackEmittedAny) {
        return;
      }
    } finally {
      onFallbackStatus?.call(false);
    }

    Object? rescueGeminiErr;
    try {
      final String rescueText = await _geminiService.generateContent(
        prompt,
        systemPrompt: systemPrompt,
      );
      if (rescueText.trim().isNotEmpty) {
        yield rescueText.trim();
        return;
      }
    } catch (error) {
      rescueGeminiErr = error;
      debugPrint('Layer 3 Gemini rescue failed: $error');
    }

    Object? rescueFallbackErr;
    try {
      final String rescueFallbackText = await _fallbackService.generateContent(
        prompt,
        systemPrompt: systemPrompt,
      );
      if (rescueFallbackText.trim().isNotEmpty) {
        yield rescueFallbackText.trim();
        return;
      }
    } catch (error) {
      rescueFallbackErr = error;
      debugPrint('Layer 3 Fallback rescue failed: $error');
    }

    final hasQuotaError =
        (primaryErr != null && _isQuotaError(primaryErr)) ||
        (fallbackErr != null && _isQuotaError(fallbackErr)) ||
        (rescueGeminiErr != null && _isQuotaError(rescueGeminiErr)) ||
        (rescueFallbackErr != null && _isQuotaError(rescueFallbackErr));

    if (hasQuotaError) {
      await _cooldownManager.setShortCooldown(seconds: 12);
      yield _getQuotaExceededMessage(
        lang,
        _cooldownManager.formattedRemainingTime,
      );
    } else {
      yield _getGeneralErrorMessage(lang);
    }
  }

  Future<String> sendMessage(String prompt, {String? systemPrompt}) async {
    final lang = detectLanguage(prompt);

    if (_cooldownManager.isInCooldown) {
      final waitTime = _cooldownManager.formattedRemainingTime;
      return _getBusyMessage(lang, waitTime);
    }

    Object? primaryErr;
    try {
      final res = await _geminiService.generateContent(
        prompt,
        systemPrompt: systemPrompt,
      );
      if (res.trim().isNotEmpty) return res.trim();
    } catch (e) {
      primaryErr = e;
      debugPrint('Primary sendMessage failed: $e');
    }

    Object? fallbackErr;
    try {
      final fallbackRes = await _fallbackService.generateContent(
        prompt,
        systemPrompt: systemPrompt,
      );
      if (fallbackRes.trim().isNotEmpty) return fallbackRes.trim();
    } catch (e) {
      fallbackErr = e;
      debugPrint('Fallback sendMessage failed: $e');
    }

    final hasQuotaError =
        (primaryErr != null && _isQuotaError(primaryErr)) ||
        (fallbackErr != null && _isQuotaError(fallbackErr));

    if (hasQuotaError) {
      await _cooldownManager.setShortCooldown(seconds: 12);
      return _getQuotaExceededMessage(
        lang,
        _cooldownManager.formattedRemainingTime,
      );
    }

    return _getGeneralErrorMessage(lang);
  }
}