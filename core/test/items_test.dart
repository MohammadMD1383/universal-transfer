import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

void main() {
  test('login, appointment and place survive the trip', () {
    final l = Login.parse(const Login(site: 'example.com', user: 'jim', password: r'p"\{}').text)!;
    expect((l.site, l.user, l.password), ('example.com', 'jim', r'p"\{}'));
    expect(Login.parse('not json'), null);
    final at = DateTime(2026, 12, 24, 18, 30);
    final ics = calendarEvent(title: 'Dinner; with, Sara', start: at, end: at.add(const Duration(hours: 2)), place: 'خانه', notes: 'a\nb');
    expect(kindForText(ics), ItemKind.event);
    final e = readEvent(ics);
    expect((e.title, e.start, e.place), ('Dinner; with, Sara', at, 'خانه'));
    final g = readGeo(geoUri(35.6892, 51.389, 'Azadi (north)'))!;
    expect((g.lat, g.lon, g.label), (35.6892, 51.389, 'Azadi (north)'));
    expect(kindForText('geo:1.5,-2'), ItemKind.location);
    expect(readGeo('geo:95,0'), null);
  });

  test('secrets are never previewed', () {
    expect(SendItem.text(const Login(password: 'x').text, kind: ItemKind.login).preview, null);
    expect(SendItem.text('WIFI:S:a;P:b;;').preview, null);
    expect(SendItem.text('hi').preview, 'hi');
  });
}
