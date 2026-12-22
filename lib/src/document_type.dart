/// What the user is asked to upload. Each type has its own model.
enum DocumentType {
  /// Passports, ID cards, driving licences and permits.
  identity,

  /// Invoices, bills and till receipts. An identity document counts as
  /// `NOT_DOCUMENT` here.
  invoice,
}
