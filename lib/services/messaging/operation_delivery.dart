enum OperationDelivery { legacy, phone, gateway, off }

OperationDelivery operationDelivery(Map<String, dynamic> settings) =>
    switch (settings['mobileManualMessaging']) {
      true => OperationDelivery.phone,
      false => OperationDelivery.gateway,
      _ when settings['whatsappMode'] == 'off' => OperationDelivery.off,
      _ => OperationDelivery.legacy,
    };

bool opensPhoneForOperation(Map<String, dynamic> settings) =>
    switch (operationDelivery(settings)) {
      OperationDelivery.phone || OperationDelivery.legacy => true,
      _ => false,
    };

/// An enabled archive rule owns the legacy route even when it queues review.
bool archivedReceiptOpensPhone(Map<String, dynamic> settings,
        {required bool gatewayOwnsArchive, bool stopped = false}) =>
    !stopped &&
    settings['notifyOnPayment'] != false &&
    switch (operationDelivery(settings)) {
      OperationDelivery.phone => true,
      OperationDelivery.legacy => !gatewayOwnsArchive,
      _ => false,
    };
