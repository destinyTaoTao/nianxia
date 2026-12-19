import 'search_answer_evidence.dart';
import 'search_event_time.dart';
import 'search_fact_context.dart';
import 'search_field_evidence.dart';
import 'search_identity.dart';
import 'search_payment_evidence.dart';
import 'search_price_ownership.dart';
import 'search_quantity_scope.dart';
import 'search_value_binding.dart';
import 'search_value_claim.dart';

/// A pending candidate has no final score until the second encoding is checked.
typedef SearchEvidenceFilter = bool Function(String body, double? score);

/// Compile once for a standard semantic search. Returning null lets the ranker
/// skip source reads altogether for open-ended questions. Literal and explicitly
/// related searches do not use this filter.
SearchEvidenceFilter? semanticEvidenceFor(String normalized) {
  final identity = SearchIdentity.forQuery(normalized);
  final shape = SearchAnswerEvidence.forQuery(normalized);
  final binding = SearchValueBinding.forQuery(normalized);
  final claim = SearchValueClaim.forQuery(normalized);
  final asksRate = shape == SearchAnswerEvidence.rate;
  final price = asksRate ? null : SearchPriceOwnership.forQuery(normalized);
  final payment = asksRate ? null : SearchPaymentEvidence.forQuery(normalized);
  // In a price or count question the date may identify a shipment.
  // A trailing question mark alone must not turn it into a date check.
  final event =
      price == null &&
          payment == null &&
          (shape != null || !SearchQuantityScope.asksForCount(normalized))
      ? SearchEventTime.forQuery(normalized, shape: shape)
      : null;
  final field =
      shape == null && price == null && payment == null && event == null
      ? SearchFieldEvidence.forQuery(normalized)
      : null;
  final quantity = price == null && payment == null && event == null
      ? SearchQuantityScope.forQuery(normalized, shape: shape, field: field)
      : null;
  final asksValue =
      shape != null ||
      binding != null ||
      claim != null ||
      price != null ||
      payment != null ||
      event != null ||
      field != null ||
      quantity != null;
  final context = SearchFactContext.forQuery(normalized, asksValue: asksValue);
  if (!asksValue && context == null && identity == null) return null;
  return (body, score) =>
      (identity == null || identity.permits(body)) &&
      (score == null || context == null || context.permits(body, score)) &&
      (shape == null || shape.hasValue(body, question: normalized)) &&
      (event == null || event.permits(body)) &&
      (field == null || field.permits(body)) &&
      (quantity == null || quantity.permits(body)) &&
      (binding == null || binding.permits(body)) &&
      (claim == null || claim.permits(body)) &&
      (payment == null || payment.permits(body)) &&
      (price == null ||
          price.permits(body) ||
          payment?.explicitlyWaived(body) == true);
}
