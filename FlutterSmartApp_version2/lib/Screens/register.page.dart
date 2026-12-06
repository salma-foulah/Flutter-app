import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class RegisterPage extends StatefulWidget {
  const RegisterPage({super.key});

  @override
  State<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends State<RegisterPage> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController = TextEditingController();
  bool _passwordVisible = false;
  final _formkey=GlobalKey<FormState>();

  String? _emailValidator(String? value) {
    if (value == null || value.isEmpty) {
      return 'Please enter your email';
    }
    final emailPattern = r'^[^@]+@[^@]+\.[^@]+';
    final regexp = RegExp(emailPattern);
    if (!regexp.hasMatch(value)) {
      return 'Enter a valid email address';
    }
    return null;
  }
  String? _passwordValidator(String? value){
    if(value==null || value.isEmpty){
      return 'Please entre your password';
    }
    if(value.length<6){
      return 'Password must be at least 6 characters long';
    }
    return null;
  }
  String? _confirmPasswordValidator(String? value){
    if (value == null || value.isEmpty){
      return 'Please confirm your password';
    }
    if (value!=_passwordController.text){
      return ('Password do not match !');
    }
    return null;
  }

  Future<void> registerUser() async {
    // Vérification des champs (validateurs du formulaire)
    if (!_formkey.currentState!.validate()) return;

    final email = _emailController.text.trim();
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;

    // Vérification des mots de passe
    if (password != confirmPassword) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Les mots de passe ne correspondent pas')),
      );
      return;
    }

    // Inscription avec Supabase
    try {
      await Supabase.instance.client.auth.signUp(
        email: email,
        password: password,
      );
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Inscription effectuée !')),
      );
      Navigator.pushNamed(context, '/login');
    } on AuthException catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
        appBar: AppBar(
          backgroundColor: Colors.purple,
          centerTitle: true,
          title: Text(
            "Register Page",
            style: TextStyle(
                color: Colors.white,
                fontSize: 30,
                fontWeight: FontWeight.bold),
          ),
        ),
        body: Padding(padding: EdgeInsets.symmetric(horizontal: 20.0),
            child: Form(
              key: _formkey,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [Image.asset(
                  "images/avatar.jpg",
                  width: 80,
                  height: 80,
                ),
                  SizedBox(height: 30),
                  TextFormField(
                    controller: _emailController,
                    decoration: InputDecoration(
                        labelText: 'Email',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        prefixIcon: Icon(Icons.email)),
                    validator: _emailValidator,
                  ),
                  SizedBox(height: 30),
                  TextFormField(
                    obscureText: !_passwordVisible,
                    controller: _passwordController,
                    decoration: InputDecoration(
                        labelText: 'Password',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        prefixIcon: Icon(
                            Icons.password),
                        suffixIcon: IconButton(
                            onPressed: () {
                              setState(() {_passwordVisible = !_passwordVisible;});
                            },
                            icon: Icon(_passwordVisible ? Icons.visibility : Icons
                                .visibility_off))),
                    validator: _passwordValidator,
                  ),
                  SizedBox(height: 30),
                  TextFormField(
                    obscureText: !_passwordVisible,
                    controller: _confirmPasswordController,
                    decoration: InputDecoration(
                        labelText: 'Confirm Password',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        prefixIcon: Icon(
                            Icons.password),
                        suffixIcon: IconButton(
                            onPressed: () {
                              setState(() {_passwordVisible = !_passwordVisible;});
                            },
                            icon: Icon(_passwordVisible ? Icons.visibility : Icons
                                .visibility_off))),
                    validator: _confirmPasswordValidator,
                  ),
                  SizedBox(height: 20),
                  ElevatedButton(
                      onPressed: registerUser,
                      style: ElevatedButton.styleFrom(
                          padding: EdgeInsets.symmetric(vertical: 20.0),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10.0)),
                          backgroundColor: Colors.indigo),
                      child: Text(
                        "Register",
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.bold),
                      )),
                  SizedBox(height: 20),
                  TextButton(
                      onPressed: (){
                        Navigator.pushNamed(context, '/login');
                      },
                      child: Text(
                        "Already have an account! Login Here!",
                        style: TextStyle(
                            color: Colors.purple,
                            fontSize: 20,
                            fontStyle: FontStyle.italic),
                      )),
                ],
              ),
            )
        )
    );
  }
}