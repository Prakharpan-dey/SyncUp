import 'package:objectbox/objectbox.dart';

/// How far one account's data on this phone has caught up with the server.
///
/// In the database rather than in preferences, so that it is saved in the same
/// step as the data it speaks for. Ahead of it, changes would be missed.
@Entity()
class SyncStateOB {
  @Id()
  int obId = 0;

  @Unique()
  String userId;

  /// From the server's last answer, to be handed back as it came.
  String cursor;

  SyncStateOB({this.obId = 0, required this.userId, required this.cursor});
}
