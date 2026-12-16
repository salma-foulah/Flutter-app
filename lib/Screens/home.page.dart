import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.purple,
        centerTitle: true,
        title: Text(
          "Home Page",
          style: TextStyle(
            color: Colors.white,
            fontSize: 30,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      drawer: Drawer(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            DrawerHeader(
                decoration: BoxDecoration(gradient: LinearGradient(
                    colors: [Colors.lightBlue,Colors.green],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter)),
                child:Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    CircleAvatar(
                      backgroundImage: AssetImage("images/avatar.jpg"),
                      radius: 30,
                    ),
                    Text(
                        "Salma Foulah",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontStyle: FontStyle.italic),
                    ),
                    Text(
                      Supabase.instance.client.auth.currentUser?.email ?? "",
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontStyle: FontStyle.italic),
                    )
                  ],
                ),
            ),
            ListTile(
              leading: Icon(
                Icons.home,
                color: Colors.indigo,
              ),
              title: Text("Covid Tracker"),
              onTap: (){
                Navigator.pop(context);
              },
            ),
            Divider(
              height: 20,
              color: Colors.purple,
            ),
            ListTile(
              leading: Icon(
                Icons.chat,
                color: Colors.blue,
              ),
              title: Text("Chat"),
              onTap: (){
                Navigator.pop(context);
                Navigator.pushNamed(context, '/ai_chat');
              },
            ),
            Divider(
              height: 20,
              color: Colors.purple,
            ),
            ListTile(
              leading: Icon(
                Icons.map_sharp,
                color: Colors.purpleAccent,
              ),
              title: Text("Smart Geo Assistant"),
              onTap: (){
                Navigator.pop(context);
                Navigator.pushNamed(context, '/smart-geo-assist');
              },
            ),
            Divider(
              height: 20,
              color: Colors.purple,
            ),
            ListTile(
              leading: Icon(
                Icons.account_circle,
                color: Colors.orange,
              ),
              title: Text("Profile"),
              onTap: (){
                Navigator.pop(context);
              },
            ),
            Divider(
              height: 20,
              color: Colors.purple,
            ),
            ListTile(
              leading: Icon(
                Icons.settings,
                color: Colors.teal,
              ),
              title: Text("Settings"),
              onTap: (){
                Navigator.pop(context);
              },
            ),
            Divider(
              height: 20,
              color: Colors.purple,
            ),
            ListTile(
              leading: Icon(
                Icons.logout,
                color: Colors.pink,
              ),
              title: Text("Logout"),
              onTap: () async {
                // On garde le navigator avant de fermer le Drawer
                final navigator = Navigator.of(context);
                navigator.pop();
                await Supabase.instance.client.auth.signOut();
                navigator.pushNamedAndRemoveUntil('/login', (route) => false);
              },
            ),
            Divider(
              height: 20,
              color: Colors.purple,
            ),
          ],
        ),
      ),
      body: Center(
        child: Text(
          'Welcome to the home page',
          style: TextStyle(
            color: Colors.purple,
            fontSize: 30,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}
