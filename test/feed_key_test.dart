import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/services/feed_key.dart';

void main() {
  test('paging is stripped and filters are sorted', () {
    expect(
      feedKey('/teams/12/skills', {'season[]': 204, 'page': 3, 'per_page': 250}),
      '/teams/12/skills?season[]=204',
    );
    expect(
      feedKey('/seasons', {'program[]': 1, 'active': true}),
      '/seasons?active=true&program[]=1',
    );
    expect(feedKey('/events/9/divisions/1/matches'),
        '/events/9/divisions/1/matches');
  });

  test('null filters vanish (the apps pass optional ones as null)', () {
    expect(feedKey('/teams/5/events', {'season[]': null}), '/teams/5/events');
  });

  test('repeated filters are one key regardless of order', () {
    final a = feedKey('/teams', {'id[]': [3, 1, 2]});
    final b = feedKey('/teams', {'id[]': [2, 3, 1]});
    expect(a, b);
    expect(a, '/teams?id[]=1&id[]=2&id[]=3');
  });

  test('parse is the inverse of build', () {
    final key = feedKey('/teams', {'id[]': [7, 8], 'program[]': 1});
    final (path, q) = parseFeedKey(key);
    expect(path, '/teams');
    expect(q['id[]'], ['7', '8']);
    expect(q['program[]'], ['1']);
    expect(feedKey(path, q), key);
  });

  test('only known endpoints are feed keys (the queue is client-writable)', () {
    expect(isFeedKey('/events/64806/divisions/1/rankings'), isTrue);
    expect(isFeedKey('/teams/123/awards?season[]=204'), isTrue);
    expect(isFeedKey('/teams?number[]=1698V&program[]=1'), isTrue);
    expect(isFeedKey('/users/1'), isFalse);
    expect(isFeedKey("/events/1?x='; drop table x;--"), isFalse);
    expect(isFeedKey('/events/1/../../admin'), isFalse);
    expect(isFeedKey('/events/${'1' * 400}'), isFalse);
  });

  test('object vs list endpoints', () {
    expect(isObjectPath('/events/12'), isTrue);
    expect(isObjectPath('/teams/12'), isTrue);
    expect(isObjectPath('/events/12/teams'), isFalse);
    expect(isObjectPath('/seasons'), isFalse);
  });
}
