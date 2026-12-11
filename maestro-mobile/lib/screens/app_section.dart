enum AppSection {
  dashboard('Dashboard'),
  students('Students'),
  calendar('Calendar'),
  messages('Messages'),
  payments('Payments'),
  bookingRequests('Booking Requests'),
  settings('Settings');

  const AppSection(this.label);

  final String label;
}
