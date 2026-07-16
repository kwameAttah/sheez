import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import '../data/storefront_repository.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// One collected answer, in the wire shape the repository expects.
typedef _Response = ({
  String questionId,
  String? optionId,
  String? textResponse,
});

/// Screen 6 of the storefront — the guided feedback flow (mirrors
/// `client/src/features/order/FeedbackFlow.tsx`).
///
/// Loads the published feedback form for [slug], then walks the customer through
/// it one question at a time (icon cards / free text / a 1–5 rating), following
/// each option's branching action, and submits the collected responses once at
/// the end. [onDone] returns to the storefront welcome.
class FeedbackView extends ConsumerStatefulWidget {
  const FeedbackView({super.key, required this.slug, required this.onDone});

  final String slug;

  /// Return to the storefront welcome (used by the error/empty/thank-you exits).
  final VoidCallback onDone;

  @override
  ConsumerState<FeedbackView> createState() => _FeedbackViewState();
}

class _FeedbackViewState extends ConsumerState<FeedbackView> {
  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final form = ref.watch(storeFeedbackFormProvider(widget.slug));

    return ColoredBox(
      color: Sf.cream50,
      child: SafeArea(
        // Capped like the other storefront form flows so questions don't
        // stretch on desktop.
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: form.when(
              loading: () => Center(
                child: CircularProgressIndicator(
                  valueColor: AlwaysStoppedAnimation(brand.brand500),
                ),
              ),
              error: (_, __) => _MessageState(
                icon: Icons.wifi_off_rounded,
                title: "We couldn't load the feedback form.",
                subtitle: 'Check your connection and try again.',
                buttonLabel: 'Back to menu',
                onPressed: widget.onDone,
              ),
              data: (data) => data == null || data.questions.isEmpty
                  ? _MessageState(
                      icon: Icons.chat_bubble_outline_rounded,
                      title: 'No feedback form is available right now.',
                      subtitle: 'Please check back later.',
                      buttonLabel: 'Back to menu',
                      onPressed: widget.onDone,
                    )
                  : _FeedbackFlow(
                      slug: widget.slug,
                      form: data,
                      onDone: widget.onDone,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Flow
// ---------------------------------------------------------------------------

enum _Stage { question, followUp, submitting, submitted, error }

/// The interactive flow, mounted only once we have a non-empty form so the
/// question/response state never has to cope with a null form.
class _FeedbackFlow extends ConsumerStatefulWidget {
  const _FeedbackFlow({
    required this.slug,
    required this.form,
    required this.onDone,
  });

  final String slug;
  final FeedbackFormData form;
  final VoidCallback onDone;

  @override
  ConsumerState<_FeedbackFlow> createState() => _FeedbackFlowState();
}

class _FeedbackFlowState extends ConsumerState<_FeedbackFlow> {
  _Stage _stage = _Stage.question;
  int _index = 0;
  final List<_Response> _responses = [];

  // Per-question transient selection (cleared on advance).
  String? _selectedOptionId;
  int? _selectedRating;
  final _textController = TextEditingController();

  // Follow-up text state (for a FOLLOW_UP_TEXT option).
  _Response? _pendingResponse;
  String _followUpPrompt = '';
  final _followUpController = TextEditingController();

  String? _errorMessage;

  List<FeedbackQuestion> get _questions => widget.form.questions;
  FeedbackQuestion get _current => _questions[_index];
  bool get _isLast => _index == _questions.length - 1;

  @override
  void dispose() {
    _textController.dispose();
    _followUpController.dispose();
    super.dispose();
  }

  // ---- navigation ----

  int _indexOf(String questionId) =>
      _questions.indexWhere((q) => q.id == questionId);

  /// Record [response] and advance to the next question — honouring an explicit
  /// branch target when given, otherwise falling back to the next in order
  /// (robustness over cleverness). Submits when there's nothing left.
  void _advance(_Response response, {String? nextQuestionId}) {
    _responses.add(response);

    var next = -1;
    if (nextQuestionId != null && nextQuestionId.isNotEmpty) {
      next = _indexOf(nextQuestionId);
    }
    if (next < 0) next = _index + 1;

    if (next >= _questions.length) {
      _submit();
      return;
    }

    setState(() {
      _index = next;
      _selectedOptionId = null;
      _selectedRating = null;
      _textController.clear();
      _stage = _Stage.question;
    });
  }

  // ---- icon-card options ----

  void _onOptionTap(FeedbackOption option) {
    if (_selectedOptionId != null) return; // already chosen — ignore re-taps
    setState(() => _selectedOptionId = option.id);

    final response = (
      questionId: _current.id,
      optionId: option.id,
      textResponse: null,
    );

    // Brief delay so the selected card's highlight reads before we move on.
    Future.delayed(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      switch (option.action) {
        case 'THANK_YOU':
          _responses.add(response);
          _submit();
        case 'FOLLOW_UP_TEXT':
          setState(() {
            _pendingResponse = response;
            _followUpPrompt = (option.followUpPrompt ?? '').trim().isNotEmpty
                ? option.followUpPrompt!.trim()
                : 'Tell us more…';
            _followUpController.clear();
            _stage = _Stage.followUp;
          });
        case 'NEXT_QUESTION':
        default:
          _advance(response, nextQuestionId: option.nextQuestionId);
      }
    });
  }

  // ---- rating ----

  void _onRatingTap(int value) {
    if (_selectedRating != null) return;
    setState(() => _selectedRating = value);
    Future.delayed(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      _advance((
        questionId: _current.id,
        optionId: null,
        textResponse: '$value',
      ));
    });
  }

  // ---- free text ----

  void _onTextContinue() {
    final text = _textController.text.trim();
    if (_current.isRequired && text.isEmpty) return;
    _advance((
      questionId: _current.id,
      optionId: null,
      textResponse: text.isEmpty ? null : text,
    ));
  }

  void _onTextSkip() {
    _advance((questionId: _current.id, optionId: null, textResponse: null));
  }

  /// An ICON_CARDS question with no options would dead-end; let the customer
  /// continue past it instead (mirrors the web fallback).
  void _onEmptyCardsContinue() {
    _advance((questionId: _current.id, optionId: null, textResponse: null));
  }

  // ---- follow-up text ----

  void _backFromFollowUp() {
    setState(() {
      _selectedOptionId = null;
      _pendingResponse = null;
      _stage = _Stage.question;
    });
  }

  void _submitFollowUp() {
    final pending = _pendingResponse;
    if (pending == null) return;
    final text = _followUpController.text.trim();
    _responses.add((
      questionId: pending.questionId,
      optionId: pending.optionId,
      textResponse: text.isEmpty ? null : text,
    ));
    _submit();
  }

  // ---- submit ----

  Future<void> _submit() async {
    setState(() {
      _stage = _Stage.submitting;
      _errorMessage = null;
    });
    try {
      await ref
          .read(storefrontRepositoryProvider)
          .submitFeedback(widget.slug, responses: List.of(_responses));
      if (!mounted) return;
      setState(() => _stage = _Stage.submitted);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _stage = _Stage.error;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Something went wrong. Please try again.';
        _stage = _Stage.error;
      });
    }
  }

  /// Retry a failed submission — the responses are still collected, so just
  /// re-send them.
  void _retrySubmit() => _submit();

  @override
  Widget build(BuildContext context) {
    switch (_stage) {
      case _Stage.submitting:
        return const _SubmittingState();
      case _Stage.submitted:
        return _ThankYouState(onDone: widget.onDone);
      case _Stage.error:
        return _MessageState(
          icon: Icons.error_outline_rounded,
          title: 'Something went wrong',
          subtitle: _errorMessage ?? 'Please try again.',
          buttonLabel: 'Try again',
          onPressed: _retrySubmit,
          secondaryLabel: 'Back to menu',
          onSecondary: widget.onDone,
        );
      case _Stage.followUp:
        return _FollowUpView(
          prompt: _followUpPrompt,
          controller: _followUpController,
          onBack: _backFromFollowUp,
          onSubmit: _submitFollowUp,
        );
      case _Stage.question:
        return _QuestionView(
          question: _current,
          index: _index,
          total: _questions.length,
          isLast: _isLast,
          selectedOptionId: _selectedOptionId,
          selectedRating: _selectedRating,
          textController: _textController,
          onBack: widget.onDone,
          onOptionTap: _onOptionTap,
          onRatingTap: _onRatingTap,
          onTextContinue: _onTextContinue,
          onTextSkip: _onTextSkip,
          onEmptyCardsContinue: _onEmptyCardsContinue,
        );
    }
  }
}

// ---------------------------------------------------------------------------
// Question screen
// ---------------------------------------------------------------------------

class _QuestionView extends StatelessWidget {
  const _QuestionView({
    required this.question,
    required this.index,
    required this.total,
    required this.isLast,
    required this.selectedOptionId,
    required this.selectedRating,
    required this.textController,
    required this.onBack,
    required this.onOptionTap,
    required this.onRatingTap,
    required this.onTextContinue,
    required this.onTextSkip,
    required this.onEmptyCardsContinue,
  });

  final FeedbackQuestion question;
  final int index;
  final int total;
  final bool isLast;
  final String? selectedOptionId;
  final int? selectedRating;
  final TextEditingController textController;
  final VoidCallback onBack;
  final ValueChanged<FeedbackOption> onOptionTap;
  final ValueChanged<int> onRatingTap;
  final VoidCallback onTextContinue;
  final VoidCallback onTextSkip;
  final VoidCallback onEmptyCardsContinue;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final progress = (index + 1) / total;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FlowHeader(onBack: onBack),
        // Progress bar.
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(Sf.radiusPill),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: Sf.cream200,
              valueColor: AlwaysStoppedAnimation(brand.brand500),
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 28, 22, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  question.text,
                  textAlign: TextAlign.center,
                  style: Sf.display(24, height: 1.2),
                ),
                const SizedBox(height: 8),
                Text(
                  'Question ${index + 1} of $total',
                  textAlign: TextAlign.center,
                  style: Sf.body(13, color: Sf.ink400),
                ),
                const SizedBox(height: 26),
                _answer(),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _answer() {
    switch (question.type) {
      case 'RATING':
        return _RatingSelector(selected: selectedRating, onSelect: onRatingTap);
      case 'TEXT_INPUT':
        return _TextAnswer(
          controller: textController,
          placeholder: question.placeholder,
          isRequired: question.isRequired,
          isLast: isLast,
          onContinue: onTextContinue,
          onSkip: onTextSkip,
        );
      case 'ICON_CARDS':
      default:
        if (question.options.isEmpty) {
          // Don't dead-end an options-less card question.
          return SfPrimaryButton(
            label: isLast ? 'Submit' : 'Continue',
            icon: Icons.chevron_right_rounded,
            onPressed: onEmptyCardsContinue,
          );
        }
        return _IconCardGrid(
          options: question.options,
          selectedOptionId: selectedOptionId,
          onTap: onOptionTap,
        );
    }
  }
}

// ---------------------------------------------------------------------------
// Icon cards
// ---------------------------------------------------------------------------

class _IconCardGrid extends StatelessWidget {
  const _IconCardGrid({
    required this.options,
    required this.selectedOptionId,
    required this.onTap,
  });

  final List<FeedbackOption> options;
  final String? selectedOptionId;
  final ValueChanged<FeedbackOption> onTap;

  @override
  Widget build(BuildContext context) {
    final locked = selectedOptionId != null;
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: options.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.15,
      ),
      itemBuilder: (context, i) {
        final option = options[i];
        final isSelected = selectedOptionId == option.id;
        return _IconCard(
          option: option,
          isSelected: isSelected,
          dimmed: locked && !isSelected,
          onTap: locked ? null : () => onTap(option),
        );
      },
    );
  }
}

class _IconCard extends StatelessWidget {
  const _IconCard({
    required this.option,
    required this.isSelected,
    required this.dimmed,
    required this.onTap,
  });

  final FeedbackOption option;
  final bool isSelected;
  final bool dimmed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final tint = _sentimentColor(option.sentiment, brand);
    final emoji = _emojiFor(option.iconName);

    return AnimatedScale(
      scale: isSelected ? 1.04 : 1,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      child: AnimatedOpacity(
        opacity: dimmed ? 0.5 : 1,
        duration: const Duration(milliseconds: 180),
        child: Material(
          color: isSelected ? _tintBg(tint, brand) : Sf.surface,
          borderRadius: BorderRadius.circular(Sf.radiusCard),
          child: InkWell(
            borderRadius: BorderRadius.circular(Sf.radiusCard),
            onTap: onTap,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Sf.radiusCard),
                border: Border.all(
                  color: isSelected ? tint : Sf.cream200,
                  width: isSelected ? 2 : 1,
                ),
                boxShadow: isSelected ? Sf.warmShadow : null,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (emoji != null)
                    Text(emoji, style: const TextStyle(fontSize: 34))
                  else
                    Icon(_iconFor(option.iconName), color: tint, size: 34),
                  const SizedBox(height: 10),
                  Text(
                    option.label,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Sf.body(
                      14,
                      weight: FontWeight.w600,
                      color: Sf.ink700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// A faint sentiment-tinted background for the selected card.
  Color _tintBg(Color tint, BrandPalette brand) {
    switch (option.sentiment) {
      case 'POSITIVE':
        return Sf.sage50;
      case 'NEGATIVE':
        return Sf.danger.withValues(alpha: 0.08);
      default:
        return brand.brand50;
    }
  }
}

// ---------------------------------------------------------------------------
// Rating
// ---------------------------------------------------------------------------

class _RatingSelector extends StatelessWidget {
  const _RatingSelector({required this.selected, required this.onSelect});

  final int? selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final locked = selected != null;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var n = 1; n <= 5; n++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: AnimatedOpacity(
                  opacity: locked && n > selected! ? 0.4 : 1,
                  duration: const Duration(milliseconds: 150),
                  child: IconButton(
                    iconSize: 44,
                    padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(),
                    splashRadius: 28,
                    onPressed: locked ? null : () => onSelect(n),
                    icon: Icon(
                      locked && n <= selected!
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: locked && n <= selected!
                          ? brand.brand500
                          : Sf.cream300,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Poor', style: Sf.body(12, color: Sf.ink400)),
              Text('Excellent', style: Sf.body(12, color: Sf.ink400)),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Free text (within a question)
// ---------------------------------------------------------------------------

class _TextAnswer extends StatefulWidget {
  const _TextAnswer({
    required this.controller,
    required this.placeholder,
    required this.isRequired,
    required this.isLast,
    required this.onContinue,
    required this.onSkip,
  });

  final TextEditingController controller;
  final String? placeholder;
  final bool isRequired;
  final bool isLast;
  final VoidCallback onContinue;
  final VoidCallback onSkip;

  @override
  State<_TextAnswer> createState() => _TextAnswerState();
}

class _TextAnswerState extends State<_TextAnswer> {
  @override
  void initState() {
    super.initState();
    // Re-evaluate the Continue button's enabled state as the user types.
    widget.controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final canContinue =
        !widget.isRequired || widget.controller.text.trim().isNotEmpty;
    return Column(
      children: [
        _SfTextField(
          controller: widget.controller,
          hint: widget.placeholder ?? 'Type your answer…',
          autofocus: true,
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            if (!widget.isRequired) ...[
              Expanded(
                child: _GhostButton(label: 'Skip', onPressed: widget.onSkip),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: SfPrimaryButton(
                label: widget.isLast ? 'Submit' : 'Continue',
                icon: Icons.chevron_right_rounded,
                onPressed: canContinue ? widget.onContinue : null,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Follow-up text screen
// ---------------------------------------------------------------------------

class _FollowUpView extends StatelessWidget {
  const _FollowUpView({
    required this.prompt,
    required this.controller,
    required this.onBack,
    required this.onSubmit,
  });

  final String prompt;
  final TextEditingController controller;
  final VoidCallback onBack;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FlowHeader(onBack: onBack),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 28, 22, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  prompt,
                  textAlign: TextAlign.center,
                  style: Sf.display(23, height: 1.2),
                ),
                const SizedBox(height: 8),
                Text(
                  'Your feedback helps us improve (optional)',
                  textAlign: TextAlign.center,
                  style: Sf.body(13.5, color: Sf.ink600, height: 1.4),
                ),
                const SizedBox(height: 24),
                _SfTextField(
                  controller: controller,
                  hint: 'Type your feedback here…',
                  autofocus: true,
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: _GhostButton(label: 'Skip', onPressed: onSubmit),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SfPrimaryButton(
                        label: 'Submit',
                        icon: Icons.send_rounded,
                        onPressed: onSubmit,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Terminal states
// ---------------------------------------------------------------------------

class _SubmittingState extends StatelessWidget {
  const _SubmittingState();

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(
            valueColor: AlwaysStoppedAnimation(brand.brand500),
          ),
          const SizedBox(height: 18),
          Text(
            'Submitting your feedback…',
            style: Sf.body(14.5, color: Sf.ink600),
          ),
        ],
      ),
    );
  }
}

/// The sage-check thank-you screen (mirrors the confirmation view's success
/// badge treatment).
class _ThankYouState extends StatelessWidget {
  const _ThankYouState({required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(26, 32, 26, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Center(child: _SuccessBadge()),
          const SizedBox(height: 24),
          Text(
            'Thank you for your feedback!',
            textAlign: TextAlign.center,
            style: Sf.display(26, height: 1.2),
          ),
          const SizedBox(height: 8),
          Text(
            'Your feedback helps us improve. We appreciate you taking the time!',
            textAlign: TextAlign.center,
            style: Sf.body(14.5, color: Sf.ink600, height: 1.5),
          ),
          const SizedBox(height: 28),
          SfPrimaryButton(
            label: 'Back to menu',
            icon: Icons.chevron_right_rounded,
            onPressed: onDone,
          ),
        ],
      ),
    ),
  );
}

/// A simple centered icon + title + subtitle with a primary (and optional
/// secondary) action — used for the loading-error, empty, and submit-error
/// states.
class _MessageState extends StatelessWidget {
  const _MessageState({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.buttonLabel,
    required this.onPressed,
    this.secondaryLabel,
    this.onSecondary,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String buttonLabel;
  final VoidCallback onPressed;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(26),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(icon, color: Sf.ink400, size: 42),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Sf.display(19, height: 1.25),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: Sf.body(13.5, color: Sf.ink600, height: 1.5),
          ),
          const SizedBox(height: 22),
          SfPrimaryButton(label: buttonLabel, onPressed: onPressed),
          if (secondaryLabel != null && onSecondary != null) ...[
            const SizedBox(height: 11),
            _GhostButton(label: secondaryLabel!, onPressed: onSecondary!),
          ],
        ],
      ),
    ),
  );
}

/// Sage gradient check inside a soft pulsing ring (the confirmation view's
/// success badge, kept local so this file owns its own animation lifecycle).
class _SuccessBadge extends StatefulWidget {
  const _SuccessBadge();

  @override
  State<_SuccessBadge> createState() => _SuccessBadgeState();
}

class _SuccessBadgeState extends State<_SuccessBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 124,
    height: 124,
    child: Stack(
      alignment: Alignment.center,
      children: [
        AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final t = _controller.value;
            return Opacity(
              opacity: (0.7 * (1 - t)).clamp(0.0, 1.0),
              child: Transform.scale(
                scale: 0.9 + 0.35 * t,
                child: Container(
                  width: 104,
                  height: 104,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Sf.sage600.withValues(alpha: 0.55),
                      width: 2,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        Container(
          width: 104,
          height: 104,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Sf.sage500, Sf.sage700],
            ),
            boxShadow: [
              BoxShadow(
                color: Color(0x66456B50),
                blurRadius: 34,
                offset: Offset(0, 16),
              ),
            ],
          ),
          child: const Icon(Icons.check_rounded, color: Colors.white, size: 52),
        ),
      ],
    ),
  );
}

// ---------------------------------------------------------------------------
// Shared bits
// ---------------------------------------------------------------------------

/// Header row with a back chip (mirrors the tracking view's header chip).
class _FlowHeader extends StatelessWidget {
  const _FlowHeader({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
    child: Row(
      children: [
        _BackButton(onPressed: onBack),
        const SizedBox(width: 12),
        Text('Feedback', style: Sf.display(18)),
      ],
    ),
  );
}

class _BackButton extends StatelessWidget {
  const _BackButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Material(
    color: Sf.surface,
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onPressed,
      child: Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Sf.cream200),
        ),
        child: const Icon(
          Icons.chevron_left_rounded,
          color: Sf.ink700,
          size: 26,
        ),
      ),
    ),
  );
}

/// Cream-outline ghost button (matches the confirmation view's `.btn-ghost`).
class _GhostButton extends StatelessWidget {
  const _GhostButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      borderRadius: BorderRadius.circular(Sf.radiusInput),
      onTap: onPressed,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          border: Border.all(color: Sf.cream300),
        ),
        padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 18),
        alignment: Alignment.center,
        child: Text(
          label,
          style: Sf.body(15.5, weight: FontWeight.w600, color: Sf.ink700),
        ),
      ),
    ),
  );
}

/// Multiline cream-filled text field styled to the storefront input look.
class _SfTextField extends StatelessWidget {
  const _SfTextField({
    required this.controller,
    required this.hint,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final String hint;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return TextField(
      controller: controller,
      autofocus: autofocus,
      maxLines: 4,
      minLines: 4,
      textCapitalization: TextCapitalization.sentences,
      style: Sf.body(15, color: Sf.ink900, height: 1.4),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: Sf.body(15, color: Sf.ink400),
        filled: true,
        fillColor: Sf.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          borderSide: const BorderSide(color: Sf.cream200),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          borderSide: const BorderSide(color: Sf.cream200),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          borderSide: BorderSide(color: brand.brand400, width: 1.5),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Mapping helpers
// ---------------------------------------------------------------------------

/// Sentiment → tint: POSITIVE→sage, NEUTRAL→brand, NEGATIVE→danger.
Color _sentimentColor(String sentiment, BrandPalette brand) {
  switch (sentiment) {
    case 'POSITIVE':
      return Sf.sage600;
    case 'NEGATIVE':
      return Sf.danger;
    default:
      return brand.brand500;
  }
}

/// Emoji for the simple sentiment icon names the form authoring tool emits, so
/// the cards read warmly without bundling an icon font (mirrors the lucide set
/// used by the web `FeedbackFlow`). Returns null when there's no obvious emoji
/// (we fall back to a Material glyph via [_iconFor]).
String? _emojiFor(String? name) {
  switch (name) {
    case 'heart':
      return '❤️';
    case 'smile':
      return '😊';
    case 'meh':
      return '😐';
    case 'frown':
      return '🙁';
    case 'chef-hat':
      return '👨‍🍳';
    case 'thumbs-up':
      return '👍';
    case 'thumbs-down':
      return '👎';
    case 'zap':
      return '⚡';
    case 'clock':
    case 'hourglass':
      return '⏱️';
    default:
      return null;
  }
}

/// Material fallback glyph for icon names without an emoji mapping.
IconData _iconFor(String? name) {
  switch (name) {
    case 'check':
      return Icons.check_circle_rounded;
    case 'minus':
      return Icons.remove_rounded;
    case 'star':
      return Icons.star_rounded;
    default:
      return Icons.chat_bubble_outline_rounded;
  }
}
