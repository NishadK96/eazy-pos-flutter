/// Also handles messages persisted by older versions of the offline queue.
String syncErrorMessage(String message) {
  final text = message.toLowerCase();
  if (text.contains('failed host lookup') || text.contains('errno = 11001')) {
    return 'This device could not resolve the ERP address. Check the network and DNS before retrying.';
  }
  if (text.contains('timeoutexception')) {
    return 'ERP did not respond in time. Check the order and any printed tickets before retrying.';
  }
  return message;
}
