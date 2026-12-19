// Nearest-rank percentiles include the first observation. Keep it separately
// visible so a slow first interaction cannot be hidden by later samples.
Map<String, int> timingDistribution(String name, List<int> microseconds) {
  final sorted = microseconds.toList()..sort();
  int percentile(double p) => sorted[(p * sorted.length).ceil() - 1];
  return {
    '${name}FirstUs': microseconds.first,
    '${name}P50Us': percentile(.50),
    '${name}P95Us': percentile(.95),
    '${name}MaxUs': sorted.last,
  };
}
