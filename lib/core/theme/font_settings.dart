import 'package:flutter/material.dart';
import 'font_preferences.dart';

class FontSettings extends StatelessWidget {
  const FontSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final ar = Localizations.localeOf(context).languageCode == 'ar';
    return ValueListenableBuilder<FontChoice>(
      valueListenable: FontPreferences.current,
      builder: (context, fonts, _) => Card(
        child: ListTile(
          leading: const Icon(Icons.text_fields),
          title: Text(ar ? 'خطوط التطبيق والإيصالات' : 'App & receipt fonts'),
          subtitle: Text(
            [
              FontPreferences.english[fonts.english] ?? 'Noto Sans',
              FontPreferences.arabic[fonts.arabic] ?? 'Noto Kufi Arabic',
            ].join(' · '),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) => _Picker(initial: fonts, ar: ar),
          ),
        ),
      ),
    );
  }
}

class _Picker extends StatefulWidget {
  const _Picker({required this.initial, required this.ar});
  final FontChoice initial;
  final bool ar;
  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  late FontChoice choice = widget.initial;
  bool saving = false;
  bool failed = false;
  bool get ar => widget.ar;

  Future<void> save() async {
    setState(() => saving = true);
    try {
      await FontPreferences.save(choice);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted)
        setState(() {
          saving = false;
          failed = true;
        });
    }
  }

  Widget menu(bool arabic) {
    final options = arabic ? FontPreferences.arabic : FontPreferences.english;
    return InputDecorator(
      decoration: InputDecoration(
        labelText: arabic
            ? (ar ? 'العربية' : 'Arabic')
            : (ar ? 'الإنجليزية' : 'English'),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          isExpanded: true,
          isDense: true,
          value: (arabic ? choice.arabic : choice.english) ?? '',
          items: [
            DropdownMenuItem(
              value: '',
              child: Text(ar ? 'تلقائي' : 'Automatic'),
            ),
            for (final item in options.entries)
              DropdownMenuItem(value: item.key, child: Text(item.value)),
          ],
          onChanged: saving
              ? null
              : (value) {
                  final selected = value == '' ? null : value;
                  setState(
                    () => choice = arabic
                        ? (english: choice.english, arabic: selected)
                        : (english: selected, arabic: choice.arabic),
                  );
                },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sample = TextStyle(
      fontFamily: choice.english ?? 'NotoSans',
      fontFamilyFallback: [choice.arabic ?? 'NotoKufiArabic'],
      fontSize: 18,
      height: 1.6,
    );
    return AlertDialog(
      title: Text(ar ? 'خطوط التطبيق والإيصالات' : 'App & receipt fonts'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                ar
                    ? 'تُطبق على هذا الجهاز وعلى الإيصالات المحلية وتذاكر المطبخ. يحتفظ الخيار التلقائي بخط القالب.'
                    : 'Applies on this device to the app, offline receipts and kitchen tickets. Automatic keeps the template font.',
              ),
              const SizedBox(height: 18),
              menu(false),
              const SizedBox(height: 16),
              menu(true),
              const SizedBox(height: 16),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      Text('Chicken burger × 2', style: sample),
                      Text(
                        'برجر دجاج بدون مايونيز',
                        style: sample,
                        textDirection: TextDirection.rtl,
                      ),
                      const Divider(),
                      Text(
                        'Total  18.00  الإجمالي',
                        style: sample.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ),
              if (failed)
                Text(ar ? 'تعذر الحفظ' : 'Could not save fonts. Please retry.'),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving
              ? null
              : () => setState(() => choice = FontPreferences.defaults),
          child: Text(ar ? 'إعادة ضبط' : 'Reset'),
        ),
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: Text(ar ? 'إلغاء' : 'Cancel'),
        ),
        FilledButton(
          onPressed: saving ? null : save,
          child: Text(ar ? 'حفظ' : 'Save'),
        ),
      ],
    );
  }
}
