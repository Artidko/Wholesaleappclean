import 'package:flutter/material.dart';
import '../../services/auth_service.dart';
import '../shared/widgets.dart'; // AppLogo

class SignUpPage extends StatefulWidget {
  const SignUpPage({super.key});

  @override
  State<SignUpPage> createState() => _SignUpPageState();
}

class _SignUpPageState extends State<SignUpPage> {
  final _form = GlobalKey<FormState>();
  final _nameCtl = TextEditingController();
  final _emailCtl = TextEditingController();
  final _phoneCtl = TextEditingController();
  final _pwCtl = TextEditingController();
  final _cpwCtl = TextEditingController();

  bool _obscure1 = true;
  bool _obscure2 = true;
  bool _loading = false;

  @override
  void dispose() {
    _nameCtl.dispose();
    _emailCtl.dispose();
    _phoneCtl.dispose();
    _pwCtl.dispose();
    _cpwCtl.dispose();
    super.dispose();
  }

  double _passwordStrength(String v) {
    if (v.isEmpty) return 0.0;
    double score = 0;
    if (v.length >= 6) score += 0.25;
    if (v.length >= 10) score += 0.15;
    if (RegExp(r'[A-Z]').hasMatch(v)) score += 0.2;
    if (RegExp(r'[a-z]').hasMatch(v)) score += 0.2;
    if (RegExp(r'\d').hasMatch(v)) score += 0.1;
    if (RegExp(r'[!@#\$%\^&\*\(\)_\+\-=\[\]{};:\"",.<>\/?\\|`~]').hasMatch(v)) {
      score += 0.1;
    }
    return score.clamp(0.0, 1.0).toDouble();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _loading = true);
    try {
      await AuthService.instance.signUpWithEmail(
        email: _emailCtl.text.trim(),
        password: _pwCtl.text,
        fullName: _nameCtl.text.trim(),
        phone: _phoneCtl.text.trim(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('สมัครสมาชิกสำเร็จ! กรุณาเข้าสู่ระบบ')),
      );
      Navigator.pushReplacementNamed(context, '/choose-login');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final strength = _passwordStrength(_pwCtl.text);

    InputDecoration _dec(String label, {IconData? icon}) => InputDecoration(
          labelText: label,
          prefixIcon: icon == null ? null : Icon(icon),
          border: const OutlineInputBorder(), // ดูสะอาด เรียบ
        );

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    // ---- หัวข้อเล็ก + ไอคอน ----
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                      child: Row(
                        children: [
                          Icon(Icons.person_add_alt_1,
                              size: 18,
                              color:
                                  theme.colorScheme.onSurface.withOpacity(.7)),
                          const SizedBox(width: 8),
                          Text(
                            'สมัครสมาชิก',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: .2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    const AppLogo(),
                    const SizedBox(height: 16),

                    // ---- การ์ดฟอร์ม: elevation 1, โค้ง 10px ----
                    Material(
                      elevation: 1,
                      shadowColor: Colors.black12,
                      color: theme.colorScheme.surface,
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                        child: Form(
                          key: _form,
                          autovalidateMode: AutovalidateMode.onUserInteraction,
                          child: Column(
                            children: [
                              TextFormField(
                                controller: _nameCtl,
                                decoration:
                                    _dec('ชื่อ-นามสกุล', icon: Icons.person),
                                validator: (v) => v == null || v.trim().isEmpty
                                    ? 'กรุณากรอกชื่อ-นามสกุล'
                                    : null,
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _emailCtl,
                                keyboardType: TextInputType.emailAddress,
                                decoration: _dec('อีเมล', icon: Icons.email),
                                validator: (v) {
                                  if (v == null || v.trim().isEmpty) {
                                    return 'กรุณากรอกอีเมล';
                                  }
                                  final ok = RegExp(r'^[^@]+@[^@]+\.[^@]+')
                                      .hasMatch(v.trim());
                                  if (!ok) return 'รูปแบบอีเมลไม่ถูกต้อง';
                                  return null;
                                },
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _phoneCtl,
                                keyboardType: TextInputType.phone,
                                decoration: _dec('เบอร์โทร', icon: Icons.phone),
                                validator: (v) {
                                  if (v == null || v.trim().isEmpty) {
                                    return 'กรุณากรอกเบอร์โทร';
                                  }
                                  if (v.trim().length < 9) {
                                    return 'เบอร์โทรไม่ถูกต้อง';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _pwCtl,
                                obscureText: _obscure1,
                                decoration:
                                    _dec('รหัสผ่าน', icon: Icons.lock).copyWith(
                                  suffixIcon: IconButton(
                                    onPressed: () =>
                                        setState(() => _obscure1 = !_obscure1),
                                    icon: Icon(_obscure1
                                        ? Icons.visibility
                                        : Icons.visibility_off),
                                  ),
                                ),
                                onChanged: (_) => setState(() {}),
                                validator: (v) {
                                  if (v == null || v.isEmpty) {
                                    return 'กรุณากรอกรหัสผ่าน';
                                  }
                                  if (v.length < 6) {
                                    return 'รหัสผ่านอย่างน้อย 6 ตัวอักษร';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 10),
                              // ตัวชี้วัดรหัสผ่าน: โทน primary/tertiary จาง ๆ
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: LinearProgressIndicator(
                                  value: strength,
                                  backgroundColor: cs.surfaceContainerHighest,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    strength < 0.35
                                        ? cs.error
                                        : (strength < 0.7
                                            ? cs.tertiary
                                            : cs.primary),
                                  ),
                                  minHeight: 6,
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _cpwCtl,
                                obscureText: _obscure2,
                                decoration: _dec('ยืนยันรหัสผ่าน',
                                        icon: Icons.lock_outline)
                                    .copyWith(
                                  suffixIcon: IconButton(
                                    onPressed: () =>
                                        setState(() => _obscure2 = !_obscure2),
                                    icon: Icon(_obscure2
                                        ? Icons.visibility
                                        : Icons.visibility_off),
                                  ),
                                ),
                                validator: (v) => v != _pwCtl.text
                                    ? 'รหัสผ่านไม่ตรงกัน'
                                    : null,
                              ),
                              const SizedBox(height: 16),

                              // ปุ่มสมัคร: เด่นกำลังดี
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  onPressed: _loading ? null : _submit,
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 12),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  icon: _loading
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.person_add),
                                  label: const Text('สมัครสมาชิก'),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: 14),
                    // แถบลิงก์เข้าสู่ระบบ: ใช้เส้นจาง ๆ คั่น
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Text('มีบัญชีแล้ว?'),
                        TextButton(
                          onPressed: () => Navigator.pushReplacementNamed(
                            context,
                            '/choose-login',
                          ),
                          child: const Text('เข้าสู่ระบบ'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
