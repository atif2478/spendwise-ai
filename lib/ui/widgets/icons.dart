import 'package:material_ui/material_ui.dart';

/// Icons are stored by name. A fixed list keeps the names stable in backups and
/// lets Flutter strip unused glyphs from the release build.
const Map<String, IconData> kIcons = {
  'food': Icons.restaurant_rounded, 'groceries': Icons.shopping_basket_rounded, 'transport': Icons.directions_bus_rounded,
  'fuel': Icons.local_gas_station_rounded, 'shopping': Icons.shopping_bag_rounded, 'entertainment': Icons.movie_rounded,
  'education': Icons.school_rounded, 'health': Icons.medical_services_rounded, 'bills': Icons.receipt_long_rounded,
  'rent': Icons.home_rounded, 'travel': Icons.flight_rounded, 'care': Icons.spa_rounded, 'subscription': Icons.autorenew_rounded,
  'gift': Icons.card_giftcard_rounded, 'other': Icons.category_rounded, 'salary': Icons.payments_rounded,
  'freelance': Icons.laptop_mac_rounded, 'business': Icons.storefront_rounded, 'investment': Icons.trending_up_rounded,
  'bonus': Icons.star_rounded, 'cash': Icons.payments_rounded, 'bank': Icons.account_balance_rounded,
  'savings': Icons.savings_rounded, 'phone': Icons.smartphone_rounded, 'card': Icons.credit_card_rounded,
  'wallet': Icons.account_balance_wallet_rounded, 'goal': Icons.flag_rounded, 'shield': Icons.health_and_safety_rounded,
  'car': Icons.directions_car_rounded, 'beach': Icons.beach_access_rounded, 'pets': Icons.pets_rounded,
  'baby': Icons.child_care_rounded, 'sport': Icons.sports_cricket_rounded, 'gym': Icons.fitness_center_rounded,
  'coffee': Icons.local_cafe_rounded, 'electric': Icons.bolt_rounded, 'water': Icons.water_drop_rounded,
  'internet': Icons.wifi_rounded, 'mosque': Icons.mosque_rounded, 'charity': Icons.volunteer_activism_rounded,
  'tools': Icons.build_rounded, 'book': Icons.menu_book_rounded, 'game': Icons.sports_esports_rounded,
  'family': Icons.family_restroom_rounded, 'group': Icons.groups_rounded,
  'alert': Icons.error_outline_rounded, 'trend': Icons.query_stats_rounded, 'up': Icons.arrow_upward_rounded,
  'down': Icons.arrow_downward_rounded, 'duplicate': Icons.content_copy_rounded, 'chart': Icons.pie_chart_rounded,
  'calendar': Icons.calendar_today_rounded,
};

/// The ones offered when choosing an icon.
final List<String> kPickableIcons = kIcons.keys.take(45).toList();

const List<int> kPalette = [
  0xFF1BAF7A, 0xFF3987E5, 0xFFEB6834, 0xFFEDA100, 0xFFE87BA4, 0xFF7A6FE0, 0xFF2F9FB5, 0xFFE34948,
  0xFF9A7B2E, 0xFF5B7FA6, 0xFF20A4C4, 0xFFC26BC9, 0xFF5C6BD6, 0xFFD1618F, 0xFF6B9E3F, 0xFF8B98B0,
];

IconData iconFor(String? name) => kIcons[name] ?? Icons.category_rounded;
