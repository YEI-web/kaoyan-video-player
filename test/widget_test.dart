import 'package:flutter_test/flutter_test.dart';
import 'package:kaoyan_player/models.dart';

void main() {
  test('课时按数字自然排序', () {
    final names = ['第10讲.mp4', '第2讲.mp4', '第1讲.mp4', '第21讲.mp4'];
    names.sort(naturalCompare);
    expect(names, ['第1讲.mp4', '第2讲.mp4', '第10讲.mp4', '第21讲.mp4']);
  });

  test('时长格式化', () {
    expect(formatDuration(const Duration(seconds: 75)), '01:15');
    expect(formatDuration(const Duration(hours: 1, minutes: 2, seconds: 3)),
        '01:02:03');
  });
}
