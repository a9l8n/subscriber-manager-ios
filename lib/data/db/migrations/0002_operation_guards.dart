import '../migration.dart';

/// حارس تكرار العمليات بين السجلات المستوردة والجديدة.
///
/// الفهرس الجزئي في v1 يفرض التفرّد بين الصفوف الجديدة فقط. هذا الترحيل يضيف
/// مشغّلات تمنع أي صف جديد من إعادة استخدام `op_id` موجود أصلاً (قديم أو جديد)
/// دون أي حذف أو تعديل للمكرر التاريخي.
final Migration migration0002OperationGuards = Migration(
  version: 2,
  name: 'operation_guards',
  statements: [
    '''
    CREATE TRIGGER trg_tx_new_op_insert
    BEFORE INSERT ON transactions
    WHEN NEW.origin = 'new' AND NEW.op_id <> ''
      AND EXISTS (SELECT 1 FROM transactions WHERE op_id = NEW.op_id)
    BEGIN
      SELECT RAISE(ABORT, 'duplicate operation id');
    END
    ''',
    '''
    CREATE TRIGGER trg_tx_new_op_update
    BEFORE UPDATE OF op_id, origin ON transactions
    WHEN NEW.origin = 'new' AND NEW.op_id <> ''
      AND EXISTS (
        SELECT 1 FROM transactions
        WHERE op_id = NEW.op_id AND row_uid <> OLD.row_uid
      )
    BEGIN
      SELECT RAISE(ABORT, 'duplicate operation id');
    END
    ''',
  ],
);
