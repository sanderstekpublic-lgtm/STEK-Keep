import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'appearance.dart';
import 'editors.dart' show isAdult, pickBirthday, saveBirthday;
import 'recollection.dart' show searchText;
import 'vault.dart';

// Asked once on each device, new or upgraded. An empty file beside the vaults
// says that the card was passed. A refusal leaves nothing, so a wrong choice
// can be changed here or on the next start.
Future<File> firstStartMark() async =>
    File('${(await getApplicationSupportDirectory()).path}/first-start');

Future<bool> firstStartDue() async => !await (await firstStartMark()).exists();

Future<void> passFirstStart() async => (await firstStartMark()).create();

// The place is compared with [_closed] and forgotten: it is not saved, sent or
// read anywhere else. The date of birth is asked only when the vault has none
// that passes.
class FirstStart extends StatefulWidget {
  final Vault vault;
  final VoidCallback passed;
  const FirstStart(this.vault, this.passed, {super.key});
  @override
  State<FirstStart> createState() => _FirstStartState();
}

class _FirstStartState extends State<FirstStart>
    with PageOperation<FirstStart> {
  String? country, region;
  DateTime? birth;
  bool loaded = false, askBirth = true;

  @override
  void initState() {
    super.initState();
    run('Opening', () async {
      birth = await widget.vault.declaredBirthday();
      askBirth = !isAdult(birth);
      loaded = true;
    });
  }

  Future<void> chooseCountry() async {
    final next = await _choose(context, 'Country', _countries, country);
    if (next == null || next == country || !mounted) return;
    setState(() {
      country = next;
      region = null;
    });
  }

  Future<void> chooseRegion(String label, List<String> regions) async {
    final next = await _choose(context, label, regions, region);
    if (next != null && mounted) setState(() => region = next);
  }

  Future<void> chooseBirth() async {
    final next = await pickBirthday(context, birth);
    if (next != null && mounted) setState(() => birth = next);
  }

  Future<void> enter() => run('Saving', () async {
    if (askBirth) await saveBirthday(widget.vault, birth!);
    await passFirstStart();
    if (mounted) widget.passed();
  });

  @override
  Widget build(BuildContext context) {
    if (!loaded && problem == null) {
      return const KeepBackdrop(child: SizedBox.expand());
    }
    final regions = _regions[country];
    final refused = _closed.contains(region)
        ? 'Keep isn’t available in California or New York.'
        : birth != null && !isAdult(birth)
        ? 'Keep is for adults aged 18 and over.'
        : null;
    final ready =
        country != null &&
        (regions == null || region != null) &&
        birth != null &&
        refused == null;
    Widget row(String id, String label, String? value, VoidCallback open) =>
        identifiedControl(
          'keep.start.$id',
          ListTile(
            title: Text(label),
            trailing: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 190),
              child: Text(
                value ?? 'Choose',
                style: value == null
                    ? rowValue
                    : rowValue.copyWith(color: paper),
                textAlign: TextAlign.end,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            onTap: busy ? null : open,
          ),
        );
    return KeepBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Image.asset(
                        'assets/keep-mark.png',
                        width: 112,
                        excludeFromSemantics: true,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Welcome to Keep',
                      textAlign: TextAlign.center,
                      style: heading.copyWith(fontSize: 28),
                    ),
                    const SizedBox(height: 24),
                    rowCard([
                      row('country', 'Country', country, chooseCountry),
                      if (regions != null)
                        row(
                          'region',
                          _regionLabel(country!),
                          region,
                          () => chooseRegion(_regionLabel(country!), regions),
                        ),
                      if (askBirth)
                        row(
                          'birthday',
                          'Date of birth',
                          birth == null
                              ? null
                              : MaterialLocalizations.of(
                                  context,
                                ).formatShortDate(birth!),
                          chooseBirth,
                        ),
                    ]),
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: refused != null
                          ? Semantics(
                              liveRegion: true,
                              child: Text(
                                refused,
                                style: const TextStyle(color: danger),
                              ),
                            )
                          : Text(
                              'Where you live is not saved or sent.${askBirth ? ' Your vault and encrypted backups include your date of birth. Device sync leaves it out.' : ''}',
                              style: const TextStyle(color: muted),
                            ),
                    ),
                    if (problem != null) problemText(context, problem!),
                    const SizedBox(height: 24),
                    identifiedControl(
                      'keep.start.continue',
                      FilledButton(
                        onPressed: ready && !busy ? enter : null,
                        child: const Text('Continue'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<String?> _choose(
  BuildContext context,
  String title,
  List<String> names,
  String? chosen,
) => dialog<String>(context, edge: true, (_) => _Choice(title, names, chosen));

class _Choice extends StatefulWidget {
  final String title;
  final List<String> names;
  final String? chosen;
  const _Choice(this.title, this.names, this.chosen);
  @override
  State<_Choice> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choice> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final found = [
      for (final name in widget.names)
        if (searchText('$name ${_alsoCalled[name] ?? ''}').contains(query))
          name,
    ];
    return adaptiveDialog(
      context,
      widget.title,
      Column(
        spacing: 8,
        children: [
          identifiedControl(
            'keep.start.search',
            TextField(
              autofocus: true,
              autocorrect: false,
              decoration: searchDecoration('Search'),
              onChanged: (v) => setState(() => query = searchText(v.trim())),
              onSubmitted: (_) {
                if (found.length == 1) Navigator.pop(context, found.single);
              },
            ),
          ),
          Expanded(
            child: found.isEmpty
                ? emptyState('No matches')
                : ListView.builder(
                    itemCount: found.length,
                    itemBuilder: (c, i) => ListTile(
                      title: Text(found[i]),
                      selected: found[i] == widget.chosen,
                      trailing: found[i] == widget.chosen
                          ? const Icon(Icons.check)
                          : null,
                      onTap: () => Navigator.pop(c, found[i]),
                    ),
                  ),
          ),
        ],
      ),
      [dialogButton(context, 'Cancel')],
      width: 440,
      height: 560,
      full:
          MediaQuery.sizeOf(context).width < 600 ||
          MediaQuery.sizeOf(context).height < 480,
    );
  }
}

const _closed = {'California', 'New York'};

String _regionLabel(String country) =>
    country == 'Canada' ? 'Province or territory' : 'State';

const _alsoCalled = {
  'United States': 'USA U.S. America',
  'United Kingdom': 'UK Great Britain England Scotland Wales Northern Ireland',
  'United Arab Emirates': 'UAE',
  'Czechia': 'Czech Republic',
  'Türkiye': 'Turkey',
  'Myanmar': 'Burma',
  'Netherlands': 'Holland',
  // A keyboard types the straight apostrophe.
  'Côte d’Ivoire': "Ivory Coast Cote d'Ivoire",
  'Eswatini': 'Swaziland',
  'Macao': 'Macau',
  'Timor-Leste': 'East Timor',
  'Cape Verde': 'Cabo Verde',
  'Congo (Kinshasa)': 'DRC Democratic Republic of the Congo',
  'Congo (Brazzaville)': 'Republic of the Congo',
  'Vatican City': 'Holy See',
  'District of Columbia': 'Washington DC D.C.',
};

const _regions = {
  'United States': [
    'Alabama', 'Alaska', 'Arizona', 'Arkansas', 'California', 'Colorado', //
    'Connecticut', 'Delaware', 'District of Columbia', 'Florida', 'Georgia',
    'Hawaii', 'Idaho', 'Illinois', 'Indiana', 'Iowa', 'Kansas', 'Kentucky',
    'Louisiana', 'Maine', 'Maryland', 'Massachusetts', 'Michigan',
    'Minnesota', 'Mississippi', 'Missouri', 'Montana', 'Nebraska', 'Nevada',
    'New Hampshire', 'New Jersey', 'New Mexico', 'New York',
    'North Carolina', 'North Dakota', 'Ohio', 'Oklahoma', 'Oregon',
    'Pennsylvania', 'Rhode Island', 'South Carolina', 'South Dakota',
    'Tennessee', 'Texas', 'Utah', 'Vermont', 'Virginia', 'Washington',
    'West Virginia', 'Wisconsin', 'Wyoming',
  ],
  'Canada': [
    'Alberta', 'British Columbia', 'Manitoba', 'New Brunswick', //
    'Newfoundland and Labrador', 'Northwest Territories', 'Nova Scotia',
    'Nunavut', 'Ontario', 'Prince Edward Island', 'Quebec', 'Saskatchewan',
    'Yukon',
  ],
};

const _countries = [
  'Afghanistan', 'Åland Islands', 'Albania', 'Algeria', 'American Samoa', //
  'Andorra', 'Angola', 'Anguilla', 'Antarctica', 'Antigua and Barbuda',
  'Argentina', 'Armenia', 'Aruba', 'Australia', 'Austria', 'Azerbaijan',
  'Bahamas', 'Bahrain', 'Bangladesh', 'Barbados', 'Belarus', 'Belgium',
  'Belize', 'Benin', 'Bermuda', 'Bhutan', 'Bolivia',
  'Bosnia and Herzegovina', 'Botswana', 'Brazil',
  'British Indian Ocean Territory', 'British Virgin Islands', 'Brunei',
  'Bulgaria', 'Burkina Faso', 'Burundi', 'Cambodia', 'Cameroon', 'Canada',
  'Cape Verde', 'Caribbean Netherlands', 'Cayman Islands',
  'Central African Republic', 'Chad', 'Chile', 'China', 'Christmas Island',
  'Cocos (Keeling) Islands', 'Colombia', 'Comoros', 'Congo (Brazzaville)',
  'Congo (Kinshasa)', 'Cook Islands', 'Costa Rica', 'Côte d’Ivoire',
  'Croatia', 'Cuba', 'Curaçao', 'Cyprus', 'Czechia', 'Denmark', 'Djibouti',
  'Dominica', 'Dominican Republic', 'Ecuador', 'Egypt', 'El Salvador',
  'Equatorial Guinea', 'Eritrea', 'Estonia', 'Eswatini', 'Ethiopia',
  'Falkland Islands', 'Faroe Islands', 'Fiji', 'Finland', 'France',
  'French Guiana', 'French Polynesia', 'French Southern Territories',
  'Gabon', 'Gambia', 'Georgia', 'Germany', 'Ghana', 'Gibraltar', 'Greece',
  'Greenland', 'Grenada', 'Guadeloupe', 'Guam', 'Guatemala', 'Guernsey',
  'Guinea', 'Guinea-Bissau', 'Guyana', 'Haiti', 'Honduras', 'Hong Kong',
  'Hungary', 'Iceland', 'India', 'Indonesia', 'Iran', 'Iraq', 'Ireland',
  'Isle of Man', 'Israel', 'Italy', 'Jamaica', 'Japan', 'Jersey', 'Jordan',
  'Kazakhstan', 'Kenya', 'Kiribati', 'Kosovo', 'Kuwait', 'Kyrgyzstan',
  'Laos', 'Latvia', 'Lebanon', 'Lesotho', 'Liberia', 'Libya',
  'Liechtenstein', 'Lithuania', 'Luxembourg', 'Macao', 'Madagascar',
  'Malawi', 'Malaysia', 'Maldives', 'Mali', 'Malta', 'Marshall Islands',
  'Martinique', 'Mauritania', 'Mauritius', 'Mayotte', 'Mexico',
  'Micronesia', 'Moldova', 'Monaco', 'Mongolia', 'Montenegro',
  'Montserrat', 'Morocco', 'Mozambique', 'Myanmar', 'Namibia', 'Nauru',
  'Nepal', 'Netherlands', 'New Caledonia', 'New Zealand', 'Nicaragua',
  'Niger', 'Nigeria', 'Niue', 'Norfolk Island', 'North Korea',
  'North Macedonia', 'Northern Mariana Islands', 'Norway', 'Oman',
  'Pakistan', 'Palau', 'Palestine', 'Panama', 'Papua New Guinea',
  'Paraguay', 'Peru', 'Philippines', 'Pitcairn Islands', 'Poland',
  'Portugal', 'Puerto Rico', 'Qatar', 'Réunion', 'Romania', 'Russia',
  'Rwanda', 'Saint Barthélemy', 'Saint Helena', 'Saint Kitts and Nevis',
  'Saint Lucia', 'Saint Martin', 'Saint Pierre and Miquelon',
  'Saint Vincent and the Grenadines', 'Samoa', 'San Marino',
  'São Tomé and Príncipe', 'Saudi Arabia', 'Senegal', 'Serbia',
  'Seychelles', 'Sierra Leone', 'Singapore', 'Sint Maarten', 'Slovakia',
  'Slovenia', 'Solomon Islands', 'Somalia', 'South Africa',
  'South Georgia and the South Sandwich Islands', 'South Korea',
  'South Sudan', 'Spain', 'Sri Lanka', 'Sudan', 'Suriname',
  'Svalbard and Jan Mayen', 'Sweden', 'Switzerland', 'Syria', 'Taiwan',
  'Tajikistan', 'Tanzania', 'Thailand', 'Timor-Leste', 'Togo', 'Tokelau',
  'Tonga', 'Trinidad and Tobago', 'Tunisia', 'Türkiye', 'Turkmenistan',
  'Turks and Caicos Islands', 'Tuvalu', 'U.S. Virgin Islands', 'Uganda',
  'Ukraine', 'United Arab Emirates', 'United Kingdom', 'United States',
  'Uruguay', 'Uzbekistan', 'Vanuatu', 'Vatican City', 'Venezuela',
  'Vietnam', 'Wallis and Futuna', 'Western Sahara', 'Yemen', 'Zambia',
  'Zimbabwe',
];
