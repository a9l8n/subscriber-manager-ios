# MILANO Central API — الأساس (CS0)

> نطاق هذه الوثيقة: ما نُفِّذ فعلاً في `lib/server/` وترحيل `0009` واختباراته.
> ما لم يُنفَّذ مذكور صراحة ولا يُدَّعى.

## الفكرة

برنامج MILANO واحد على حاسبة المحل هو السيرفر المركزي ومصدر الحقيقة. الواجهات
الأخرى (حاسبة البيت، iPhone، Android) تتصل به عبر API بإصدار واضح، ولا تحمل
قواعد مالية مستقلة.

## المسارات المنفّذة (v1)

| الطريقة | المسار | المصادقة | الصلاحية | الغرض |
|---|---|---|---|---|
| GET | `/api/v1/health` | عام | — | حالة الخدمة والإصدار والوقت فقط |
| POST | `/api/v1/auth/login` | عام (محدد معدل) | — | دخول الوكيل ببيانات بوابة FTTH |
| POST | `/api/v1/auth/pair` | عام (محدد معدل) | — | اقتران جهاز برمز أحادي الاستخدام |
| POST | `/api/v1/auth/logout` | جلسة | — | إلغاء الجلسة الحالية |
| GET | `/api/v1/auth/session` | جلسة | — | هوية الوكيل والدور والصلاحيات |
| GET | `/api/v1/server/status` | جلسة | `server.admin` | إصدار المخطط والأجهزة والجلسات |
| POST | `/api/v1/devices/pairing-code` | جلسة | `server.admin` | إصدار رمز اقتران بدور |
| GET | `/api/v1/devices` | جلسة | `server.admin` | الأجهزة وحالاتها |
| POST | `/api/v1/devices/:id/revoke` | جلسة + مفتاح تكرار | `server.admin` | إلغاء جهاز وجلساته |
| GET | `/api/v1/audit` | جلسة | `server.admin` | سجل التدقيق بترقيم offset/limit |

- الترويسة `Authorization: Bearer <token>`.
- كل استجابة تحمل `X-Api-Version: 1` و`X-Request-Id` و`Cache-Control: no-store`.
- النجاح: `{"data": ..., "requestId": ...}` · الفشل: `{"error": {"code", "message"}, "requestId"}`.

## الأمان

- **كلمة مرور البوابة لا تُخزَّن ولا تُسجَّل**: تُمرَّر إلى `PortalAuthenticator` ثم تُنسى.
- **الرموز**: 256 بت عشوائية، تُخزَّن SHA-256 فقط. الرمز يُعرض مرة واحدة.
- **الجلسات**: صلاحية مطلقة (افتراضي 12 ساعة)، إلغاء فوري، وتحديث «آخر استخدام» مرة/دقيقة.
- **الأدوار**: `owner` (البوابة فقط) · `partner` · `manager` · `employee` · `viewer`. الفحص على السيرفر لكل طلب.
- **جهاز الشريك** (`partner`): كل الصلاحيات بهوية جهاز مستقلة. الاقتران يعيد مرة واحدة `deviceSecret`
  (تُخزَّن بصمته فقط)، و`POST /api/v1/auth/renew` بـ`deviceId` و`deviceSecret` يعيد جلسة جديدة لنفس
  الجهاز ويلغي السابقة. يسقط السر بالإلغاء أو الخروج أو الإهمال 30 يوماً أو استعادة نسخة.
  من يحصل على السر يملك صلاحيات كاملة حتى يُلغى الجهاز: احفظه في التخزين المحمي، وألغِ الجهاز المفقود فوراً.
- **التدقيق**: `GET /api/v1/audit` يعيد `actor` (معرّف الجهاز) و`actorName` لكل مدخل منسوب لجهاز.
- **الاقتران**: رمز 16 حرفاً من أبجدية بلا أحرف متشابهة، يُخزَّن مجزّأً، أحادي الاستخدام، 10 دقائق.
- **إلغاء الجهاز**: يلغي كل جلساته فوراً؛ الطلب نفسه idempotent.
- **التدقيق**: إلحاق فقط، مع تنقية المفاتيح الحساسة والرموز المكتشفة بالشكل.
- **سجل الوصول**: الطريقة والمسار والحالة والمدة ومعرّف الطلب فقط — لا أجسام ولا ترويسات.
- **الاستماع الآمن**: عند تمرير شهادة السيرفر (`ServerTlsConfig`) يستمع الخادم بـTLS فقط
  (`HttpServer.bindSecure`) ولا يوجد رجوع إلى HTTP. أي عنوان غير loopback يتطلب موافقة
  صريحة (`allowLan`) **و**TLS معاً عبر حارس واحد (`ensureBindingAllowed`)؛ لا اتصال غير آمن.
- **هوية السيرفر لدى العميل**: `CertificatePinSet` يثبّت الشهادة بمحتوى DER الكامل، ويرفض
  أي شهادة غير مثبتة حتى لو أصدرتها جهة معروفة، ولا يوفر أي تعطيل للتحقق.
  شهادة الإنتاج المعتمدة تبقى من إجراءات المالك (R17)؛ الاختبارات تولّد شهادة مؤقتة وحذفها.
- **حد المعدل**: 5 محاولات دقيقة لكل IP للدخول/الاقتران، و120 طلباً دقيقة لكل جهاز.
- **حجم الطلب**: حد افتراضي 1 MiB، ورفض 413 قبل المعالجة.
- **الأخطاء الداخلية**: 500 برسالة عامة؛ تفاصيل الاستثناء لا تُرسل للعميل.

## جداول الترحيل 0009

`api_identity` (صف واحد) · `api_devices` · `api_sessions` · `api_pairing_codes` ·
`api_idempotency` · `api_audit_log` + 3 فهارس. لا تمس أي جدول مالي.

## التكرار (Idempotency)

- الترويسة `Idempotency-Key` إلزامية للمسارات المعلَّمة.
- النطاق لكل جهاز: `(device_id, idem_key)`.
- نفس المفتاح + نفس البصمة = إعادة الرد المحفوظ بلا تنفيذ.
- نفس المفتاح + بصمة مختلفة = 409 `idempotency_conflict`.
- طلب متزامن ثانٍ = 409 `idempotency_in_progress` مع `Retry-After`.
- فشل التنفيذ يحرر المفتاح؛ الصف العالق يُستصلح بعد 10 دقائق. العمليات المالية
  المستقبلية يجب أن تستخدم مفتاح العملية الدائم داخل نفس المعاملة (حماية إضافية).

## الاختبارات (57 جديدة)

- **20 وحدة:** مصفوفة الأدوار، خصائص الرموز، محدد المعدل بساعة وهمية، تنقية التدقيق، وموصّل البوابة (فشل مغلق بلا اسم مخترع، `self.id`، رفض الاسم الفارغ، رسائل أخطاء بلا كلمة مرور).
- **40 تكامل:** دخول ناجح/خاطئ/ناقص/انقطاع بوابة، بقاء الهوية، انتهاء الجلسة، الخروج،
  إلغاء الجهاز، دخولان متزامنان، اقتران أحادي الاستخدام/منتهٍ/بدور مالك، صلاحيات
  موظف/مشاهد، قائمة الأجهزة، إعادة الرد المحفوظ، تعارض المفتاح، تنفيذ مرة واحدة
  تحت التزامن، مفاتيح مختلفة، سجل تدقيق بلا أسرار، رفض الإدخال الخاطئ، الصحة العامة،
  404/405/400/413/429، سجل وصول بلا أسرار، حالة السيرفر بصلاحية، ودورة حياة
  `MilanoServerRuntime` (ترحيلات، منع سيرفرين داخل العملية وبين عمليات منفصلة،
  إيقاف قابل للتكرار، فشل ربط منفذ ينظّف القفل، تحرر القفل بعد انهيار قسري،
  ورفض تعريض الشبكة قبل TLS).
- **إجمالي المشروع بعد التغيير:** وحدة **689** · تكامل **467** · التحليل 0 error/warning.

## مسارات النطاق (CS2)

> نُفِّذت في `lib/server/domain/` وتُركَّب على نفس اتصال القاعدة والساعة عبر
> `centralDomainRoutes(db, clock: clock)` (لا اتصال ثانٍ ولا قاعدة موازية).
> كل مسار يعلن صلاحيته، والمسارات المتغيرة معلَّمة idempotent وتتطلب
> `Idempotency-Key`.

### المشتركون

| الطريقة | المسار | الصلاحية | الغرض |
|---|---|---|---|
| GET | `/api/v1/subscribers` | `subscribers.read` | صفحة/بحث `q` في الاسم والمستخدم والهاتف ورقم البوابة والمعرف |
| GET | `/api/v1/subscribers/:id` | `subscribers.read` | الملف + بيانات البوابة + الإيقاف + صفوف ترحيل الدين |
| GET | `/api/v1/subscribers/:id/operations` | `finance.read` | حركات السجل لهذا المشترك بترقيم |
| POST | `/api/v1/subscribers` | `subscribers.write` | إنشاء ملف (بيانات الملف فقط) |
| PATCH | `/api/v1/subscribers/:id` | `subscribers.write` | تعديل الملف بـ`expectedRevision` (قفل إصدار) |

- البحث يستخدم `LIKE ... ESCAPE`: `%` و`_` حرفان حرفيان لا وعاءان.
- العرض لا يعيد `raw_json` أبداً؛ والقيمة المالية غير الرقمية تبقى `storedAmount`
  ولا تصبح صفراً.
- لا يمكن تعديل المبالغ أو `ledger_version` أو `raw_json` من مسار المشتركين؛
  المال يُكتب فقط عبر مسارات المالية أدناه.
- إنشاء بلا `id` صريح يشتق معرّفاً حتمياً من (الجهاز، مفتاح التكرار): نفس الطلب
  لا ينشئ مشتركين.

### المالية

| الطريقة | المسار | الصلاحية | الغرض |
|---|---|---|---|
| GET | `/api/v1/finance/summary?month=yyyy-MM` | `finance.read` | ملخص المحرك: الحقول الأصلية + القيم المشتقة |
| GET | `/api/v1/finance/debts` | `finance.read` | صفوف `debt_mirror` كما هي مع ربط المشترك وعقدة الدمج (صفوف ترحيل لا تتحدث بعد الكتابة) |
| GET | `/api/v1/finance/debtors` | `finance.read` | المدينون الحاليون من المخزنين بقواعد التطبيق، ومجموعهم |
| GET | `/api/v1/finance/cycle?from=` | `finance.read` | ملخص الدورة المفتوحة أو دورة ببدايتها، وأرقام الإقفال |
| GET | `/api/v1/finance/cycles` و`/cycles/:id` | `finance.read` | أرشيف الدورات ومدينو كل دورة والمحصّل منهم |
| GET/PUT | `/api/v1/finance/promises` و`/promises/:id` | `finance.read`/`finance.write` | وعود التسديد؛ `date` فارغ يلغي، وتُلغى آلياً بسداد الدين |
| POST | `/api/v1/finance/credit-settlements` | `finance.write` | تسوية رصيد دائن (`customerId`، `amount` لا يتجاوزه) |
| POST | `/api/v1/finance/owner-entries/:id/void` | `server.admin` | إلغاء حركة مالك بسبب؛ تبقى بالسجل |
| GET | `/api/v1/finance/reconciliation` | `server.admin` | الافتتاحي والجرود وسجل التصفير والمتوقع ومعرّف المعاينة |
| POST | `/api/v1/finance/reconciliation/{opening,matches,reset,restore}` | `server.admin` | نفس خطوات مطابقة المالك في التطبيق |
| POST | `/api/v1/finance/smart-work` | `finance.write` | حركة سير العمل الذكي بنفس تحقق التطبيق |
| POST | `/api/v1/finance/debt-adjustments` | `finance.write` | تعديل الدين إلى `target` بقيد فرق واحد |
| PUT | `/api/v1/finance/merge-policy/:id` | `finance.write` | `customer` يعتمد رصيد العميل وحده |
| POST | `/api/v1/finance/removals` | `finance.write` | إلغاء مصروف/تمويل بوابة/راجع بشاهد حذف؛ الصف يبقى |
| POST | `/api/v1/finance/cycles/close` | `finance.write` | إقفال الحساب: `expectedFrom` و`ownerDue` و`ownerPaid` و`note` مع مفتاح تكرار؛ يرفض `cycle_changed`/`cycle_empty`/`portal_not_synced` |
| GET | `/api/v1/finance/owner` | `server.admin` | دفتر المالك + مستنداته |
| GET | `/api/v1/finance/operations` | `finance.read` | صفحة السجل العام بمرشحات المشترك/النوع/المصدر |
| POST | `/api/v1/finance/payments` | `finance.write` | تسديد (كامل/جزئي) مع تحقق دين اختياري |
| POST | `/api/v1/finance/charges` | `finance.write` | إضافة استحقاق |
| POST | `/api/v1/finance/activations` | `finance.write` | تفعيل/تجديد (استحقاق + قبض إن مدفوع + تكلفة بوابة) |
| POST | `/api/v1/finance/expenses` | `finance.write` | مصروف تشغيلي أو تعبئة رصيد البوابة |
| POST | `/api/v1/finance/rebates` | `finance.write` | راجع الشركة لشهر |
| POST | `/api/v1/finance/owner-entries` | `server.admin` | حركة دفتر المالك |
| POST | `/api/v1/finance/owner-settlements` | `server.admin` | تسديد حساب المالك (كامل/جزئي) |
| POST | `/api/v1/finance/archived-debt-collections` | `finance.write` | تحصيل دين مؤرشف بلقطة تخصيص يُتحقق إصدارها داخل المعاملة |
| POST | `/api/v1/finance/reversals` | `finance.write` | عكس تدقيقي بقيد تعويضي — الأصل لا يُحذف ولا يُعدَّل |

- **لا معادلة جديدة**: الملخص من `FinanceEngine` نفسه، والكتابات من
  `FinancialWorkflowService` نفسه المستخدم في التطبيق. الـAPI طبقة نقل فقط.
- **معرّف العملية**: `op1_api_<32 hex>` مشتق من SHA-256 لـ(الجهاز، مفتاح التكرار).
  لا يقبل السيرفر `operationId` من العميل، فلا يُحقن معرّف تاريخي، ونفس الطلب
  يعطي نفس المعرّف حتى لو فُقد صف التكرار المؤقت.
- أخطاء الكتابة المعروفة تُترجم صراحة: `stale_balance` و`ambiguous_subscriber`
  و`operation_conflict` و`semantic_duplicate` و`stale_snapshot` و`stale_write`
  و`needs_review` و`operation_pending` (409)، و`operation_failed` (422).
- لا تُعاد أي رسالة استثناء داخلية للعميل.

### الواتساب

| الطريقة | المسار | الصلاحية | الغرض |
|---|---|---|---|
| GET | `/api/v1/messaging/consent/:subscriberId` | `messaging.read` | الموافقة الحالية (`unknown` إن لم تُسجّل) |
| PUT | `/api/v1/messaging/consent/:subscriberId` | `messaging.write` | تسجيل موافقة صريحة مع سجل تاريخي |
| GET | `/api/v1/messaging/outbox` | `messaging.monitor` | الطابور بترقيم وتصفية المعلّق |
| GET | `/api/v1/messaging/outbox/:opId` | `messaging.monitor` | رسالة واحدة |
| GET | `/api/v1/messaging/state` | `messaging.monitor` | الإيقاف الطارئ وساعات الهدوء ووضع الإرسال |
| POST | `/api/v1/messaging/emergency-stop` | `messaging.control`؛ الرفع `settings.write` | تفعيل/رفع الإيقاف الطارئ |
| PUT | `/api/v1/messaging/quiet-hours` | `settings.write` | ضبط ساعات الهدوء |
| POST | `/api/v1/messaging/messages` | `messaging.write` | تجهيز رسالة `OutgoingMessage` في الطابور الدائم (الهاتف من المشترك) |
| POST | `/api/v1/messaging/outbox/:opId/send` | `messaging.control` | إرسال رسالة مؤهلة عبر بوابة MILANO Connect |
| POST | `/api/v1/messaging/outbox/:opId/retry` | `messaging.control` | إعادة محاولة فشل مؤكد فقط |
| POST | `/api/v1/messaging/outbox/:opId/cancel` | `messaging.control` | إلغاء رسالة لم تُرسل |
| POST | `/api/v1/messaging/cancel-stale` | `messaging.control` | إلغاء تذكيرات قديمة بعد التسديد/التجديد |
| GET | `/api/v1/messaging/dispatcher` | `messaging.monitor` | حالة الجدولة الخلفية وآخر دورة |
| PUT | `/api/v1/messaging/dispatcher` | `settings.write` | تشغيل/إيقاف الجدولة صراحةً |
| POST | `/api/v1/messaging/dispatcher/tick` | `settings.write` | دورة فورية (تتجاوز مفتاح التفعيل فقط) |
| GET | `/api/v1/messaging/templates` | `messaging.read` | القوالب والنسخة النشطة لكل نوع |
| PUT | `/api/v1/messaging/templates/:eventType/:variantId` | `messaging.write` | حفظ نسخة قالب |
| POST | `/api/v1/messaging/templates/:eventType/active` | `messaging.write` | تفعيل نسخة موجودة |
| PATCH | `/api/v1/messaging/outbox/:opId/schedule` | `messaging.control` | إعادة جدولة رسالة لم تُرسل (الصف والحمولة معاً) |

- الإرسال عبر البوابة (`WaGateway`) يستعمل `GatewayClient` نفسه في التطبيق وعقده الموثق.
  لا يُقبل رقم الهاتف من العميل: يُقرأ من المشترك، ويُرفض الإرسال إن تغيّر.
- الموافقة الصريحة (`optedIn`) شرط، والإيقاف الطارئ وساعات الهدوء يُحترمان عبر
  `claimForSend`، ووضع الإرسال `off`/المحاكاة يُحترم، ومفتاح منع التكرار هو معرّف العملية.
- رد البوابة يعني **الاستلام** فقط: الحالة `accepted` وليس `sent`، و`delivered:false`.
- **الجدولة الخلفية التلقائية وتسوية التسليم:** في `lib/server/wa_dispatcher.dart` ومسارات
  التحكم أعلاه. الخدمة معطّلة افتراضياً (`dispatch_enabled`) وتعمل داخل عملية السيرفر:

  | المرحلة | السلوك |
  |---|---|
  | الاستصلاح عند البدء | أي `sending` من عملية سابقة → `needs_review` بسبب `interrupted`؛ لا إعادة إرسال |
  | انتهاء الصلاحية | `queued/held` بعد `expires_at` → `cancelled` بسبب `expired` |
  | الإرسال | وضع `auto` فقط (أو رسائل المحاكاة في `dryRun`) وعبر `claimForSend` نفسه: موافقة، هاتف، إيقاف طارئ، هدوء، موعد، حد محاولات |
  | التسوية | `GET /messages` من البوابة بمؤشر محفوظ بعد كل صفحة، ومطابقة بمفتاح منع التكرار |
  | الدور | `backup` لا يرسل؛ ومسار الإرسال اليدوي يرفض بـ`409 backup_role` |

  `accepted` استلام فقط. `sent/delivered/read/failed/cancelled/simulated/unknown` من البوابة
  تُطبَّق بالترقية فقط (لا رجوع من `read`)، ولا تُمس رسالة حالتها المحلية `sending`.
  سجل التدقيق `wa_comm_log` يحوي المعرّف والحالة والسبب فقط بلا نص أو هاتف أو حمولة.

### المخزون (CS6 الأساس)

| الطريقة | المسار | الصلاحية | الغرض |
|---|---|---|---|
| GET | `/api/v1/inventory/products` | `inventory.read` | صفحة/بحث في المنتجات |
| POST | `/api/v1/inventory/products` | `inventory.write` | إنشاء منتج (معرّف حتمي وتكرار آمن) |
| GET | `/api/v1/inventory/products/:id` | `inventory.read` | المنتج + رصيده |
| PATCH | `/api/v1/inventory/products/:id` | `inventory.write` | تعديل بـ`expectedRevision` |
| GET | `/api/v1/inventory/stock` | `inventory.read` | الأرصدة والمتوسط |
| POST | `/api/v1/inventory/receipts` | `inventory.write` | استلام كمية أو وحدات مسلسلة |
| POST | `/api/v1/inventory/issues` | `inventory.write` | إخراج كمية أو بيع وحدة مسلسلة |
| POST | `/api/v1/inventory/returns` | `inventory.write` | مرتجع كمية بالتكلفة الأصلية أو وحدة |
| POST | `/api/v1/inventory/counts` | `inventory.count` | تسجيل الجرد: من يملك `inventory.adjust` (مالك/شريك) تُطبَّق تسويته فوراً؛ غيره يُسجَّل له مقترح معلّق (202) ولا يتغير الرصيد |
| GET | `/api/v1/inventory/counts/proposals` | `inventory.read` | مقترحات الجرد (`?status=pending`) |
| POST | `/api/v1/inventory/counts/proposals/:id/decision` | `inventory.adjust` | اعتماد (يطبّق التسوية في معاملة واحدة بشرط ثبات الرصيد منذ التسجيل) أو رفض؛ قرار واحد فقط لكل مقترح |
| GET | `/api/v1/inventory/units` | `inventory.read` | الوحدات المسلسلة (منتج/حالة) |
| GET | `/api/v1/inventory/movements` | `inventory.read` | حركات منتج |
| GET | `/api/v1/inventory/cost-history` | `inventory.read` | سجل التكلفة التاريخي |

- المبالغ تُخزَّن أعداداً صحيحة بالميكرو-دينار وتُعرض بالدينار؛ الكمية REAL.
- المتوسط المرجح للمنتجات غير المسلسلة، والتكلفة الفعلية للوحدات المسلسلة.
  تكلفة النقل تُضاف للاستلام وتُوزَّع بالتساوي مع توزيع الباقي، والإخراج يُحسب من
  التكلفة الكلية المحفوظة (بلا انحراف تراكمي)، والمرتجع بالتكلفة الأصلية.
- باركود الصنف ليس هوية الوحدة؛ السيريال والماك فريدان، والوحدة لا تُباع مرتين.
- كل تغيير تكلفة يُسجَّل في `inv_cost_history`، وسجل الحركات لا يُعدّل.
- الفواتير والمرتجع المرتبط بها والدفعات والضمان منفذة (الجدول التالي).
- **غير المنفذ:** سياسة أنواع النقل (قرار مالك)، والباركود/OCR بالكاميرا.

| الطريقة | المسار | الصلاحية | الغرض |
|---|---|---|---|
| GET/POST | `/api/v1/inventory/suppliers` و`/customers` | `inventory.read` / `.write` | قائمة وإنشاء بتكرار آمن (`?q=`، `?all=1`) |
| PATCH | `/api/v1/inventory/suppliers/:id` و`/customers/:id` | `inventory.write` | تعديل/تعطيل بـ`expectedRevision`؛ لا حذف |
| POST | `/api/v1/inventory/purchase-invoices` و`/sale-invoices` | `inventory.write` | فاتورة ذرّية مع المخزون والصندوق |
| GET | `/api/v1/inventory/invoices` و`/:id` | `inventory.read` | الفواتير |
| POST | `/api/v1/inventory/invoices/:id/returns` و`/payments` | `inventory.write` | مرتجع ودفعات الفاتورة |
| GET | `/api/v1/inventory/trade-summary` | `inventory.read` | ملخص التجارة منفصلاً عن الاشتراكات |
| GET/POST/PATCH | `/api/v1/inventory/warranty-claims` | `inventory.read` / `.write` | مطالبات الضمان |

- `warrantyDays` (0–3650) على إنشاء/تعديل المنتج. الطرف في الفاتورة اختياري، وإن ذُكر يجب أن يكون موجوداً ونشطاً.

### طبقة اتصال العملاء (CS3 مستقلة عن الواجهات)

`lib/services/central/central_api_client.dart`:
- `CentralApiConfig`: قائمة عناوين بترتيب LAN ثم Tailscale، وترفض أي عنوان غير HTTPS
  أو غير شبكة محلية خاصة، وترفض بيانات الدخول داخل الرابط.
- `CentralApiClient`: JSON مع غلاف `{data, requestId}`، مفتاح تكرار للكتابة، مهلة،
  انتقال للعنوان البديل عند تعذّر الاتصال فقط، وتذكّر آخر عنوان ناجح.
- التحقق من هوية السيرفر: `CertificateVerifier` يُفحص بعد الاتصال على الشهادة الفعلية،
  فلا تمر شهادة غير مثبتة حتى لو أصدرتها CA معروفة، ولا يوجد تعطيل للتحقق.

### الإعدادات

| الطريقة | المسار | الصلاحية | الغرض |
|---|---|---|---|
| GET | `/api/v1/settings` | `settings.read` | كل الإعدادات المصنّفة القابلة للعرض (الحساسة محجوبة عن غير المالك) |
| GET | `/api/v1/settings/:key` | `settings.read` | إعداد واحد بقيمته وإصداره |
| PUT | `/api/v1/settings/:key` | `settings.write` | كتابة بقفل إصدار `expectedRevision` + `Idempotency-Key` |

التصنيف في `lib/server/domain/settings_policy.dart`:
- `secret`: لا يُعرض ولا يُكتب أبداً (كلمات المرور والرموز ومفاتيح Google...)، ويشمل أي مفتاح يشبه سرّاً بالاسم.
- `internal`: مملوك لنظام آخر أو مشتق (سجل الديون، دفتر المالك، كاش الإشارة، طابور الواتساب...) لا يُعرض ولا يُكتب من مسار الإعدادات.
- `sensitive`: بيانات شخصية/جهازية/شبكية (`ftthPartnerId`، `ftthDeviceInfo`، `onuIp`، `officeLocation`...) تتطلب `server.admin` (المالك) فوق صلاحية الإعدادات، وتظهر `redacted` لغيره في القائمة.
- `standard`: إعدادات الواجهة والتشغيل المعروفة.
- أي مفتاح **غير مصنّف** فشل مغلق: 404.

الكتابة لا تقبل قيمة تحوي مفتاحاً يشبه سرّاً في أي عمق، وتُدقَّق بلا تسجيل القيمة
(المفتاح والإصدار فقط)، وتُعيد `409 stale_write` عند إصدار قديم.

### تصحيح التدقيق

| الطريقة | المسار | الصلاحية | الغرض |
|---|---|---|---|
| GET | `/api/v1/finance/audit-corrections` | `server.admin` | خطة التصحيح المحسوبة من القاعدة (بلا كتابة) |
| POST | `/api/v1/finance/audit-corrections` | `server.admin` + مفتاح تكرار | تطبيق ذرّي عبر `applyAuditCorrection` نفسه |

الخطة من `planAuditCorrections` الأصلية: كل الشروط يجب أن تطابق وإلا لا يُنفَّذ شيء
(all-or-nothing). لا تُقبل خطة بغير إعادة تصنيف واحدة قابلة للتطبيق، والتطبيق الثاني
يرجع `409 already_applied`، والتصحيح مسجّل في `audit_corrections` بسجل دائم.

### النسخ الاحتياطي المشفّر

| الطريقة | المسار | الصلاحية | الغرض |
|---|---|---|---|
| POST | `/api/v1/backups` | `backup.run` + مفتاح تكرار | إنشاء نسخة مشفّرة بعبارة العميل (لا تُخزَّن ولا تُسجَّل) |
| GET | `/api/v1/backups` | `backup.run` | صفوف الطابور (حالة، بصمة، وقت) و`lastRestorePoint`: أحدث نسخة سليمة وعمرها |
| GET | `/api/v1/backups/:id` | `backup.run` | تفاصيل النسخة + manifest |
| GET | `/api/v1/backups/:id/envelope` | `server.admin` | تسليم الحمولة المشفّرة بعد التحقق من بصمتها |
| GET | `/api/v1/backups/:id/verify` | `backup.run` | مطابقة الملف المحلي للبصمة المسجلة (بلا تعديل) |

- الإنشاء يستخدم `DatabaseBackupService` نفسه: لقطة متماسكة من القاعدة الحية،
  حمولة SQLCipher، ورفض النسخ إذا اكتُشف أي حقل سرّي.
- الملف `<backupId>.milano-backup.json` مشفّر فقط، بجوار القاعدة، ولا يُحذف ولا يُستبدل.
- لا يُسلَّم ملف لا يطابق بصمة `backup_queue` (409 `backup_corrupt`).
- **الاستعادة ليست مساراً شبكياً**: تحتاج إيقاف السيرفر وتأكيداً صريحاً
  (`RestoreService.commit(authorized: true)`)، وتبقى خارج الـAPI.

### اختبارات النطاق

- `test/integration/central_api_domains_test.dart`: **35 ناجحاً** — بحث عربي وترقيم، صفوف دين بلا
  دمج، حركات بلا `raw_json`، إنشاء/تعديل بقفل إصدار، ملخص مطابق للمحرك، دفتر مالك لفئة المالك،
  تسديد/استحقاق/تفعيل/مصروف/راجع/عكس/دين مؤرشف، صلاحيات المشاهد، مسارات الواتساب،
  تصنيف الإعدادات ومنع تسريب الأسرار، قفل إصدار الكتابة والتدقيق، تصحيح التدقيق مرة واحدة،
  النسخ الاحتياطي المشفّر (إنشاء/قائمة/تفاصيل/تنزيل محروس/كشف العبث)، التحكم بالجدولة الخلفية،
  القوالب وإعادة الجدولة، رفض الإرسال من السيرفر الاحتياطي، الدفعة الواحدة بحدها وتكرارها الآمن،
  ومسارات المخزون (استلام/إخراج/مرتجع/جرد/حركات/سجل تكلفة/وحدة مسلسلة/صلاحيات).
- `test/integration/inventory_service_test.dart`: **15 ناجحاً** — المتوسط المرجح، الإخراج،
  المرتجع بالتكلفة الأصلية، استنفاد التكلفة بلا بقايا، الرصيد غير الكافي، التكلفة الفعلية
  للوحدات المسلسلة وتوزيع النقل، تكرار السيريال والماك، البيع والإرجاع، الضمان، الجرد،
  قفل إصدار المنتج، وتفرّد الباركود.
- `test/integration/wa_dispatcher_test.dart`: **20 ناجحاً** — تعطيل افتراضي، إرسال مرة واحدة،
  إيقاف طارئ، ساعات هدوء، انتهاء صلاحية، استصلاح انهيار، موافقة/هاتف، فشل نقل وإعادة محاولة
  بنفس المفتاح، حد المحاولات، أوضاع الإرسال، الدور الاحتياطي، تزامن دورتين، تدقيق بلا تسريب،
  تسوية لا ترجع للخلف، حالة غامضة → مراجعة، تجاهل رسالة غير معروفة، مؤشر الاستعلام، وفشل استعلام.
- `test/integration/server_runtime_test.dart`: اختبار ربط إضافي يثبت أن مسارات النطاق تُركَّب
  على نفس القاعدة عبر `ExtraRoutesFactory` (401 من المسار بدل 404).
- `test/server/`: **47 ناجحاً** (يشمل `server_cli_test` و`portal_contract_probe_test`
  و`settings_policy_test` و`tls_test`).
- `test/integration/central_api_tls_test.dart`: **3 ناجحة** — HTTPS حقيقي بشهادة مولّدة مؤقتاً:
  التثبيت الصحيح ينجح، وبلا تثبيت أو بتثبيت خاطئ يُرفض، وعميل الـAPI المركزي يدخل ويقرأ
  ويرفض غير المثبت، وHTTP العادي لا يُقبل على منفذ TLS.
- `test/central_api_client_test.dart`: **2 ناجحان** لسياسة عنوان العميل (HTTPS أو شبكة محلية
  خاصة فقط، ورفض بيانات الدخول بالرابط).

## التفعيل الخارجي ودور السيرفر

| الطريقة | المسار | الصلاحية |
|---|---|---|
| GET | `/api/v1/finance/external-activations` | `finance.read` |
| POST | `/api/v1/finance/external-activations/detect` و`/:id/confirm` و`/:id/dismiss` | `finance.write` + مفتاح تكرار |
| GET | `/api/v1/server/role` | `server.admin` |
| POST | `/api/v1/server/handover` و`/handover/cancel` و`/promote` و`/demote` | `server.admin` |

- «مفعّل من الشركة» بلا أثر مالي. لا مزامنة بوابة تلقائية على السيرفر بعد.
- الكتابة مسموحة فقط لدور `primary` غير المسيَّج على الحاسبة التي تملك ملف `<db>.node`.
- تذكيرات الواتساب القديمة بعد التسديد/التجديد تُلغى قبل الإرسال (`409 reminder_obsolete` يدوياً).
- السيرفر مربوط بأول حساب وكيل دخل (`403 agent_mismatch` لغيره).

## فتح عقد البوابة بأمان (CS1)

`lib/server/portal_contract_probe.dart` + `tool/portal_contract_probe.dart`:
يوصف شكل استجابة `/api/current-user` المحفوظة في ملف **بأسماء الحقول والأنواع
فقط**، بلا طباعة أي قيمة نصية أو رقمية، وبلا أي اتصال شبكي. الملف الحقيقي لا
يُرفع للمستودع. بعد توثيق حقل الاسم الحقيقي يُكتب محلّل الهوية ويُحقن في
`FtthApiPortalAuthenticator`؛ حتى ذلك الحين يفشل الدخول برسالة صريحة ولا يُخترع اسم.

## إضافات V6

| الطريقة | المسار | الصلاحية | الوظيفة |
|---|---|---|---|
| GET | `/api/v1/inventory/invoices/:id/charges` | `inventory.read` | رسوم فاتورة الشراء |
| POST | `/api/v1/inventory/charges/:id/payments` | `inventory.write` + مفتاح تكرار | دفع أجرة آجلة (لا تُعيد تقييم المخزون) |
| GET | `/api/v1/inventory/units?q=` | `inventory.read` | بحث بالسيريال أو الماك أو باركود المنتج |
| GET | `/api/v1/messaging/types` | `messaging.read` | أنواع الرسائل وحالة كل نوع |
| PUT | `/api/v1/messaging/types/:eventType` | `settings.write` | تشغيل/إيقاف نوع |
| GET/PUT | `/api/v1/messaging/reminders` | `messaging.read` / `settings.write` | مولّد التذكيرات على السيرفر: حالته وقواعده، وتشغيله (متوقف افتراضياً) |
| PUT | `/api/v1/messaging/reminders/rules/:eventType` | `settings.write` | قاعدة نوع زمني (`expiry3d`, `expiry1d`, `expiryDay`, `afterExpiry` وحقلها `afterDays` من 1 إلى 30، `debtReminder`, `promiseDue`) أو تأكيد (`debtPaid`, `debtPartial`, `debtAdded`, `archivedDebtPaid`, `renewal`, `activation`). تأكيد التجديد/التفعيل لا يُبنى إلا بعد أن ترصد مزامنة البوابة تقدّم تاريخ الانتهاء، وأرقامه من عملية تفعيل مسجلة خلال 6 ساعات من الرصد؛ بلا عملية يبقى للمراجعة |
| GET | `/api/v1/messaging/reminders/preview` | `messaging.read` | معاينة بلا كتابة ولا إرسال |
| PUT/DELETE | `/api/v1/push/token` | جهاز مصادَق (لنفسه) | تسجيل/إزالة رمز الإشعارات |
| GET | `/api/v1/push/categories` | `settings.read` | فئات الإشعارات |
| PUT | `/api/v1/push/categories/:category` | `settings.write` | تشغيل/إيقاف فئة |
| POST | `/api/v1/backups/retention` | `server.admin` + مفتاح تكرار | `daily/weekly/monthly/warnBytes`؛ الحذف فقط مع `apply: true` |
| PUT | `/api/v1/backups/:id/protect` | `backup.run`؛ الرفع `server.admin` | حماية نسخة من الاحتفاظ |

- `POST /api/v1/inventory/purchase-invoices` يقبل `transportMode` (`external|owner_car|included`)،
  `charges[]`، `allocation` (`value|quantity|weight|manual`)، و`weight`/`chargeShare` لكل بند.
- `PUT /api/v1/messaging/consent/:subscriberId` يقبل `types[]`؛ غيابها يعني كل الأنواع.
- `POST /api/v1/inventory/counts` يتطلب `note` (سبب الجرد). الأدوار: `manager` يملك `inventory.count` فقط (يسجّل مقترحاً)، و`owner/partner` يملكان `inventory.adjust` (يعتمدون)؛ `employee`/`viewer` بلا `inventory.count`. `messaging.monitor` و`messaging.control` للمدير والمالك/الشريك فقط؛ الموظف والمشاهد 403 على المراقبة والتحكم.
- كل كتابة ناجحة تُسجَّل في `api_audit_log` بفعل `api.write` (الجهاز والمسار ومعرّف العملية، بلا الجسم).
- حمولة الإشعار: `category`, `route`, `ref` فقط.

## غير المنفذ (موانع صريحة)

- TLS وشهادة السيرفر: الآلية منفذة ومختبرة (شهادة مؤقتة في الاختبار)، لكن شهادة الإنتاج
  المعتمدة وهوية السيرفر النهائية لم تُنشأ — إجراء مالك (R17). لا تُلمس.
- استخراج اسم الوكيل الحقيقي: `FtthApiPortalAuthenticator` يستخدم `FtthApi` الحقيقي عبر واجهة
  جلسة صغيرة، لكن عقد `/api/current-user` غير موثّق في المستودع، فيبقى محلّل الاسم غير مقدَّم
  (فشل مغلق بلا اسم مخترع). لا بيانات دخول حقيقية في الاختبارات.
- خدمة Windows: `AppServerBootstrap` مربوط بمسار البدء عبر `MILANO_CENTRAL_SERVER` (معطّل افتراضياً)
  ويستمع على loopback فقط. الاستمرار بعد إغلاق الواجهة والبدء التلقائي يحتاجان خدمة Windows منفصلة؛
  مجلد `windows/` يُولَّد وقت البناء ولم يُختبر تشغيل الواجهة في هذه البيئة.
- تشغيل الخادم كخدمة Windows وربطه ببدء التطبيق (CS8): أُضيف مدخل بلا واجهة
  (`lib/main_server.dart`) و`docs/WINDOWS_SERVICE.md`، لكن مضيف خدمة SCM ومنصة بناء
  Windows ما زالا مانعين.
- إعدادات التطبيق عبر الـAPI: المفاتيح السرّية والداخلية لا تُعرض أبداً، وغير المصنّف
  فشل مغلق، والحساس يتطلب المالك. أي مفتاح جديد يجب إضافته صراحةً إلى
  `SettingsPolicy` قبل أن يصبح متاحاً.
- تصحيح التدقيق: منفذ عبر مسارات مالك السيرفر؛ تحصيل الدين المؤرشف وعكس العمليات
  منفذان في مسارات المالية (فوق §المالية).
- استعادة النسخة الاحتياطية عبر الـAPI: غير منفذة عمداً؛ تحتاج إيقاف السيرفر
  وتأكيداً صريحاً، وتبقى استخداماً محلياً عبر `RestoreService`.
- رفع النسخ إلى Google Drive/iCloud الحقيقي: المزوّد الحقيقي يحتاج أسراراً وموافقة؛
  الموجود مزوّد وهمي للاختبار فقط.
- مولّد تذكيرات الواتساب على السيرفر: لم يُنفذ (القواعد في التطبيق).
- التشغيل المستقل للجدولة كخدمة Windows: الجدولة تعمل داخل عملية السيرفر فقط، وتستمر بعد
  إغلاق الواجهة فقط إذا بقي السيرفر في الخلفية/الخدمة (CS8 المتبقي).
- ربط واجهات Windows/iOS/Android بالـAPI (CS3) وحل R15/R16.
- حسابات موظفين بكلمات مرور: اعتمدنا الاقتران بالأجهزة بدل كلمة مرور إضافية؛ القرار قابل للمراجعة.
- مرسل FCM/APNs الحقيقي، التحديثات اللحظية، والترقيم keyset بدل offset لبقية الموارد (عند الحاجة).
