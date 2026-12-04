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
