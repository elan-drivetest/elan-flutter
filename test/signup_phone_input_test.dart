import 'package:elan/core/validatator/canadian_phone.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs [input] through the same formatter chain as `CanadianPhoneField`
/// (digitsOnly, then the mask), as a paste/autofill into an empty field.
String _enter(String input, {String existing = ''}) {
  final formatters = <TextInputFormatter>[
    FilteringTextInputFormatter.digitsOnly,
    const CanadianPhoneInputFormatter(),
  ];
  var oldValue = TextEditingValue(text: existing);
  var value = TextEditingValue(
    text: input,
    selection: TextSelection.collapsed(offset: input.length),
  );
  for (final f in formatters) {
    value = f.formatEditUpdate(oldValue, value);
  }
  oldValue = value;
  return value.text;
}

/// Simulates typing [input] one character at a time.
String _type(String input) {
  var text = '';
  for (final ch in input.split('')) {
    text = _enter('$text$ch', existing: text);
  }
  return text;
}

void main() {
  group('pasted / autofilled numbers normalise and validate', () {
    const samples = [
      '+1 416 555 0134',
      '(416) 555-0134',
      '4165550134',
      '14165550134',
      '+1 (416) 555-0134',
      '+14165550134',
      '1-416-555-0134',
      '416.555.0134',
      '+1 416 555 0134 ext. 2', // extension digits are dropped
    ];
    for (final raw in samples) {
      test(raw, () {
        final shown = _enter(raw);
        expect(shown, '(416) 555-0134');
        expect(CanadianPhone.validate(shown), isNull);
        expect(CanadianPhone.toE164(shown), '+14165550134');
      });
    }
  });

  group('typed numbers', () {
    test('10 digits', () {
      final shown = _type('4165550134');
      expect(shown, '(416) 555-0134');
      expect(CanadianPhone.toE164(shown), '+14165550134');
    });

    test('with a leading country-code 1', () {
      final shown = _type('14165550134');
      expect(shown, '(416) 555-0134');
      expect(CanadianPhone.toE164(shown), '+14165550134');
    });

    test('partial number reports the missing digits, not "empty"', () {
      expect(CanadianPhone.validate(_type('41655')), 'Enter all 10 digits');
    });
  });

  test('an empty field is the only thing reported as empty', () {
    expect(CanadianPhone.validate(''), 'Please enter a phone number');
    expect(_enter(''), '');
  });

  test('digitsOf drops the country code whenever there are > 10 digits', () {
    expect(CanadianPhone.digitsOf('141655501342'), '41655501342');
    // A 10-digit string starting with 1 is left alone (and fails validation
    // as a bad area code rather than being silently rewritten).
    expect(CanadianPhone.digitsOf('1416555013'), '1416555013');
  });
}
