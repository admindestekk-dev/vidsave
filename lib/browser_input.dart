bool isHttpUrl(String input) {
  final value = input.trim();
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.isScheme('http') || uri.isScheme('https')) &&
      uri.host.isNotEmpty &&
      !value.contains(RegExp(r'\s'));
}

bool startsWithHttpScheme(String input) =>
    RegExp(r'^https?://', caseSensitive: false).hasMatch(input.trim());

Uri googleSearchUri(String query) =>
    Uri.https('www.google.com', '/search', {'q': query.trim()});
