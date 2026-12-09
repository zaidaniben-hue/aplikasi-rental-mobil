import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/models.dart';
import '../providers/app_state.dart';
import '../shell/manager_pin_dialog.dart';
import '../theme/app_theme.dart';

class LoginView extends StatefulWidget {
  const LoginView({super.key});

  @override
  State<LoginView> createState() => _LoginViewState();
}

class _LoginViewState extends State<LoginView> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController(text: 'kasir@rentdesk.id');
  final _passwordController = TextEditingController(text: 'rentdesk123');

  bool _obscurePassword = true;
  bool _rememberMe = true;
  bool _isLoading = false;
  bool _isGoogleLoading = false;
  bool _showOfflineLogin = false;
  UserRole _selectedRole = UserRole.frontDesk;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _usernameController.addListener(_onUsernameChanged);
  }

  void _onUsernameChanged() {
    final text = _usernameController.text.trim().toLowerCase();
    if (text.contains('kasir')) {
      if (_selectedRole != UserRole.frontDesk) {
        setState(() => _selectedRole = UserRole.frontDesk);
      }
    } else if (text.contains('mekanik') || text.contains('bengkel')) {
      if (_selectedRole != UserRole.mechanic) {
        setState(() => _selectedRole = UserRole.mechanic);
      }
    } else if (text.contains('owner') || text.contains('manajer') || text.contains('admin')) {
      if (_selectedRole != UserRole.manager) {
        setState(() => _selectedRole = UserRole.manager);
      }
    }
  }

  @override
  void dispose() {
    _usernameController.removeListener(_onUsernameChanged);
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _handleLogin() async {
    setState(() {
      _errorMessage = null;
      _isLoading = true;
    });

    final username = _usernameController.text.trim();
    final password = _passwordController.text.trim();

    await Future.delayed(const Duration(milliseconds: 350)); // smooth natural feedback

    if (username.isEmpty || password.isEmpty) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Harap isi nama pengguna / email dan kata sandi.';
          _isLoading = false;
        });
      }
      return;
    }

    if (!mounted) return;
    final state = context.read<AppState>();

    // The Manajer view is PIN-protected: ask before attempting the login.
    String? managerPin;
    if (_selectedRole == UserRole.manager) {
      managerPin = await showManagerPinDialog(context);
      if (managerPin == null || !mounted) {
        if (mounted) {
          setState(() => _isLoading = false);
        }
        return;
      }
    }

    final success = state.login(
      usernameOrEmail: username,
      password: password,
      role: _selectedRole,
      managerPin: managerPin,
    );

    if (!success && mounted) {
      setState(() {
        _errorMessage = state.lastAuthError ?? 'Kredensial login tidak valid.';
        _isLoading = false;
      });
    }
  }

  Future<void> _handleGoogleLogin() async {
    setState(() {
      _errorMessage = null;
      _isGoogleLoading = true;
    });

    final state = context.read<AppState>();

    // Never open the Google popup for a Manajer request that the PIN gate
    // would reject on the way back.
    String? managerPin;
    if (_selectedRole == UserRole.manager) {
      managerPin = await showManagerPinDialog(context);
      if (managerPin == null || !mounted) {
        if (mounted) {
          setState(() => _isGoogleLoading = false);
        }
        return;
      }
    }

    final err = await state.loginWithGoogle(
      preferredRole: _selectedRole,
      managerPin: managerPin,
    );

    if (mounted) {
      setState(() {
        _isGoogleLoading = false;
        if (err != null) {
          _errorMessage = err;
        }
      });
    }
  }

  void _quickFillDemo(UserRole role, String username) {
    setState(() {
      _selectedRole = role;
      _usernameController.text = username;
      _passwordController.text = 'rentdesk123';
      _errorMessage = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isWide = size.width > 900;

    return Scaffold(
      backgroundColor: AppTheme.background,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: isWide ? 1040 : 480,
              minHeight: isWide ? 580 : 0,
            ),
            decoration: BoxDecoration(
              color: AppTheme.surfaceCard,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppTheme.border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.35),
                  blurRadius: 30,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: isWide
                  ? IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Left Pane: Brand & Features Showcase
                          Expanded(
                            flex: 5,
                            child: _buildBrandingPanel(),
                          ),
                          // Divider
                          Container(width: 1, color: AppTheme.border),
                          // Right Pane: Login Form
                          Expanded(
                            flex: 6,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 36),
                              child: _buildLoginForm(),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildMobileBrandHeader(),
                          const SizedBox(height: 24),
                          _buildLoginForm(),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBrandingPanel() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 40),
      decoration: BoxDecoration(
        color: AppTheme.sidebarBackground,
        gradient: LinearGradient(
          colors: [
            AppTheme.sidebarBackground,
            AppTheme.surface.withValues(alpha: 0.8),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Logo & Name
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppTheme.primary, AppTheme.accentIndigo],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: AppTheme.primary.withValues(alpha: 0.4),
                          blurRadius: 16,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: const Icon(Icons.directions_car_filled, color: Colors.white, size: 24),
                  ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'RentDesk',
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.5,
                          ),
                        ),
                        Text(
                          'Sistem Manajemen Armada & POS Kasir',
                          style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 36),
              const Text(
                'Kelola Rental Armada dengan Presisi & Efisiensi Tinggi',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.textPrimary,
                  height: 1.3,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Aplikasi desktop terpadu untuk monitoring unit, serah terima cepat, kalkulasi denda otomatis, dan keselamatan kendaraan.',
                style: TextStyle(fontSize: 13, color: AppTheme.textSecondary, height: 1.5),
              ),
              const SizedBox(height: 28),

              // Feature Highlights
              _featureBullet(
                icon: Icons.flash_on_rounded,
                color: AppTheme.primary,
                title: 'Alur Kasir Cepat',
                desc: 'Registrasi sewa & cetak struk termal dalam < 3 menit.',
              ),
              const SizedBox(height: 14),
              _featureBullet(
                icon: Icons.shield_rounded,
                color: AppTheme.success,
                title: 'Inspeksi Bodi Visual',
                desc: 'Tandai titik lecet bodi kendaraan secara interaktif.',
              ),
              const SizedBox(height: 14),
              _featureBullet(
                icon: Icons.build_circle_rounded,
                color: AppTheme.warning,
                title: 'Auto-Lock Servis Berkala',
                desc: 'Proteksi armada mogok dengan kunci unit otomatis jatuh tempo.',
              ),
            ],
          ),
          const SizedBox(height: 28),

          // Bottom System Badge
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.surfaceInput,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: AppTheme.success,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Sistem Siap Operasional • Offline Ready & Cloud Sync',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 11, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _featureBullet({
    required IconData icon,
    required Color color,
    required String title,
    required String desc,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(7),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, color: color, size: 16),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
              const SizedBox(height: 1),
              Text(desc, style: const TextStyle(fontSize: 11, color: AppTheme.textDim)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMobileBrandHeader() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [AppTheme.primary, AppTheme.accentIndigo]),
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(Icons.directions_car_filled, color: Colors.white, size: 20),
        ),
        const SizedBox(width: 12),
        const Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('RentDesk', style: TextStyle(color: AppTheme.textPrimary, fontSize: 18, fontWeight: FontWeight.bold)),
              Text('Manajemen Rental Armada', style: TextStyle(color: AppTheme.textMuted, fontSize: 11)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLoginForm() {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Selamat Datang di RentDesk',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: AppTheme.textPrimary,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Masuk menggunakan akun Google Anda untuk sinkronisasi & pencadangan data',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 20),

          // Role Selector Tabs
          const Text(
            'PILIH MODE TAMPILAN (UI):',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.5),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _roleOption(
                  role: UserRole.frontDesk,
                  label: 'Kasir',
                  icon: Icons.person_rounded,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _roleOption(
                  role: UserRole.mechanic,
                  label: 'Mekanik',
                  icon: Icons.build_rounded,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _roleOption(
                  role: UserRole.manager,
                  label: 'Manajer',
                  icon: Icons.admin_panel_settings_rounded,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // Error Message Alert
          if (_errorMessage != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppTheme.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.danger.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded, color: AppTheme.danger, size: 16),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _errorMessage!,
                      style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],

          // Primary Google OAuth Login Button
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: const Color(0xFF0F172A),
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: const BorderSide(color: AppTheme.border),
                ),
              ),
              onPressed: _isGoogleLoading || _isLoading ? null : _handleGoogleLogin,
              child: _isGoogleLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(color: AppTheme.primary, strokeWidth: 2),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 20,
                          height: 20,
                          child: CustomPaint(painter: _GoogleLogoPainter()),
                        ),
                        const SizedBox(width: 10),
                        const Flexible(
                          child: Text(
                            'Masuk dengan Google',
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppTheme.primary.withValues(alpha: 0.25)),
            ),
            child: const Row(
              children: [
                Icon(Icons.verified_user_outlined, size: 14, color: AppTheme.primaryLight),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Login Google memakai Supabase Auth (JWT). Setiap akun adalah pemilik datanya sendiri; NIK/KTP/SIM disamarkan di UI.',
                    style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Divider + Offline/Demo fallback toggle
          Row(
            children: [
              const Expanded(child: Divider(color: AppTheme.border)),
              Flexible(
                flex: 6,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: AppTheme.textMuted,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () => setState(() => _showOfflineLogin = !_showOfflineLogin),
                  icon: Icon(
                    _showOfflineLogin ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 16,
                  ),
                  label: const Text(
                    'Masuk Mode Offline / Demo',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const Expanded(child: Divider(color: AppTheme.border)),
            ],
          ),

          if (_showOfflineLogin) ...[
            const SizedBox(height: 10),
            // Username / Email field
            const Text('Nama Pengguna atau Email (Lokal)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: AppTheme.textSecondary)),
            const SizedBox(height: 6),
            TextFormField(
              controller: _usernameController,
              style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13),
              decoration: const InputDecoration(
                hintText: 'nama@rentdesk.id atau username',
                prefixIcon: Icon(Icons.account_circle_outlined, size: 18, color: AppTheme.textMuted),
              ),
            ),
            const SizedBox(height: 12),

            // Password field
            const Text('Kata Sandi', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: AppTheme.textSecondary)),
            const SizedBox(height: 6),
            TextFormField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13),
              onFieldSubmitted: (_) => _handleLogin(),
              decoration: InputDecoration(
                hintText: '••••••••••••',
                prefixIcon: const Icon(Icons.lock_outline_rounded, size: 18, color: AppTheme.textMuted),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                    size: 18,
                    color: AppTheme.textMuted,
                  ),
                  onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
            ),
            const SizedBox(height: 10),

            Row(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: Checkbox(
                    value: _rememberMe,
                    activeColor: AppTheme.primary,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                    onChanged: (val) => setState(() => _rememberMe = val ?? true),
                  ),
                ),
                const SizedBox(width: 8),
                const Text('Ingat sesi offline', style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
              ],
            ),
            const SizedBox(height: 12),

            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: _isLoading || _isGoogleLoading ? null : _handleLogin,
                child: _isLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                      )
                    : const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text('Masuk Lokal / Offline', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                          SizedBox(width: 8),
                          Icon(Icons.arrow_forward_rounded, size: 16),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 12),

            // Quick Demo Fill
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.surfaceInput,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.touch_app_rounded, size: 14, color: AppTheme.primary),
                      SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Pintasan Uji Coba Cepat (Demo):',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textSecondary),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _demoChip(
                        label: 'Kasir Front Desk (4 Tab)',
                        role: UserRole.frontDesk,
                        email: 'kasir@rentdesk.id',
                      ),
                      _demoChip(
                        label: 'Koordinator Mekanik (4 Tab)',
                        role: UserRole.mechanic,
                        email: 'mekanik@rentdesk.id',
                      ),
                      _demoChip(
                        label: 'Manajer / Owner (6 Tab)',
                        role: UserRole.manager,
                        email: 'owner@rentdesk.id',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _roleOption({
    required UserRole role,
    required String label,
    required IconData icon,
  }) {
    final isSelected = _selectedRole == role;
    return InkWell(
      onTap: () => setState(() => _selectedRole = role),
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.primary.withValues(alpha: 0.18) : AppTheme.surfaceInput,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? AppTheme.primary : AppTheme.border,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 16,
              color: isSelected ? AppTheme.primary : AppTheme.textMuted,
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected ? AppTheme.textPrimary : AppTheme.textMuted,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _demoChip({
    required String label,
    required UserRole role,
    required String email,
  }) {
    final isSelected = _usernameController.text.trim().toLowerCase() == email.toLowerCase();
    return InkWell(
      onTap: () => _quickFillDemo(role, email),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.primary.withValues(alpha: 0.18) : AppTheme.surfaceCard,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: isSelected ? AppTheme.primary : AppTheme.border,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10,
            color: isSelected ? AppTheme.textPrimary : AppTheme.textSecondary,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _GoogleLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final strokeWidth = size.width * 0.2;
    final rect = Rect.fromLTWH(
      strokeWidth / 2,
      strokeWidth / 2,
      size.width - strokeWidth,
      size.height - strokeWidth,
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.butt;

    // Red top-left arc
    paint.color = const Color(0xFFEA4335);
    canvas.drawArc(rect, -2.55, 1.85, false, paint);
    // Yellow left arc
    paint.color = const Color(0xFFFBBC05);
    canvas.drawArc(rect, 2.35, 1.4, false, paint);
    // Green bottom arc
    paint.color = const Color(0xFF34A853);
    canvas.drawArc(rect, 0.72, 1.65, false, paint);
    // Blue right arc
    paint.color = const Color(0xFF4285F4);
    canvas.drawArc(rect, -0.1, 0.85, false, paint);

    // Blue horizontal bar
    final barPaint = Paint()
      ..color = const Color(0xFF4285F4)
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.butt;
    canvas.drawLine(
      Offset(size.width * 0.5, size.height * 0.5),
      Offset(size.width * 0.94, size.height * 0.5),
      barPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
