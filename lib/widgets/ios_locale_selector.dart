import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voice_outliner/consts.dart';
import 'package:voice_outliner/repositories/ios_speech_recognizer.dart';

class IOSLocaleSelector extends StatefulWidget {
  const IOSLocaleSelector({Key? key}) : super(key: key);

  @override
  _IOSLocaleSelectorState createState() => _IOSLocaleSelectorState();
}

class _IOSLocaleSelectorState extends State<IOSLocaleSelector> {
  late SharedPreferences sharedPreferences;
  bool isInited = false;
  Map<String, String> locales = {};
  @override
  void initState() {
    super.initState();
    init();
  }

  Future<void> init() async {
    sharedPreferences = await SharedPreferences.getInstance();
    locales = await getLocaleOptions();
    setState(() {
      // Keys are bare language codes ("en"). Older installs stored SFSpeech
      // locale ids ("en-US"); migrate to the language prefix, or "en" if the
      // model doesn't cover it, so the dropdown value always exists in items.
      final stored = sharedPreferences.getString(localeKey);
      final lang = stored?.split(RegExp("[-_]")).first.toLowerCase();
      final next = (lang != null && locales.containsKey(lang)) ? lang : "en";
      if (stored != next) {
        sharedPreferences.setString(localeKey, next);
      }
      isInited = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!isInited) {
      return const Text("loading locales...");
    }
    final items = locales.entries
        .map((entry) =>
            DropdownMenuItem(value: entry.key, child: Text(entry.value)))
        .toList(growable: false);
    items.sort((a, b) => a.value!.compareTo(b.value!));
    return DropdownButton<String>(
        icon: const Icon(Icons.language),
        menuMaxHeight: 300,
        isExpanded: true,
        items: items,
        value: locales.isEmpty
            ? null
            : (sharedPreferences.getString(localeKey) ?? "en"),
        onChanged: (v) {
          setState(() {
            sharedPreferences.setString(localeKey, v!);
          });
        });
  }
}
