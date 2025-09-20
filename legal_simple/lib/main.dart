import 'package:flutter/material.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';

void main() {
  runApp(const LegalChatbotApp());
}

class LegalChatbotApp extends StatelessWidget {
  const LegalChatbotApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Legal Chatbot',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        primarySwatch: Colors.indigo,
        scaffoldBackgroundColor: Colors.grey[100],
      ),
      home: const ChatbotScreen(),
    );
  }
}

class ChatbotScreen extends StatefulWidget {
  const ChatbotScreen({super.key});

  @override
  State<ChatbotScreen> createState() => _ChatbotScreenState();
}

class _ChatbotScreenState extends State<ChatbotScreen> {
  final TextEditingController _controller = TextEditingController();
  final List<Map<String, String>> _messages = [];
  final FlutterSoundRecorder _recorder = FlutterSoundRecorder();
  bool _isRecording = false;
  final AudioPlayer _audioPlayer = AudioPlayer();

  // ✅ Upload state
  bool _isUploading = false;
  String? _uploadedFileName;

  // ✅ Human-readable names
  final List<String> _languages = [
    "English",
    "Hindi",
    "Malayalam",
    "Tamil",
    "Telugu",
  ];

  // ✅ Google-compatible codes
  final Map<String, String> _languageCodes = {
    "English": "en",
    "Hindi": "hi",
    "Malayalam": "ml",
    "Tamil": "ta",
    "Telugu": "te",
  };

  String _selectedLanguage = "English";
  String _pdfInputLanguage = "English";
  String _summaryOutputLanguage = "English";

  @override
  void initState() {
    super.initState();
    _initRecorder();
  }

  Future<void> _initRecorder() async {
    await _recorder.openRecorder();
    if (!await Permission.microphone.isGranted) {
      await Permission.microphone.request();
    }
  }

  Future<void> _toggleRecording() async {
    if (!await Permission.microphone.isGranted) {
      await Permission.microphone.request();
      if (!await Permission.microphone.isGranted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Microphone permission denied")),
        );
        return;
      }
    }

    if (_isRecording) {
      String? path = await _recorder.stopRecorder();
      setState(() {
        _isRecording = false;
        _messages.add({"user": "🎤 Voice query sent"});
        _messages.add({"bot": "Processing voice input..."});
      });

      if (path != null) {
        var request = http.MultipartRequest(
          'POST',
          Uri.parse("http://192.168.1.5:8000/chatbot/voice_query/"),
        );
        request.files.add(await http.MultipartFile.fromPath('file', path));

        var response = await request.send();
        if (response.statusCode == 200) {
          var respData = await response.stream.bytesToString();
          final data = jsonDecode(respData);
          _handleBotResponse(data);
        } else {
          _messages.add({"bot": "⚠️ Audio upload failed"});
          setState(() {});
        }
      }
    } else {
      // Record PCM16 WAV at 16 kHz
      await _recorder.startRecorder(
        toFile: 'voice_query.wav',
        codec: Codec.pcm16WAV,
        sampleRate: 16000,
      );
      setState(() {
        _isRecording = true;
      });
    }
  }

  Future<void> _sendMessage(String message) async {
    setState(() {
      _messages.add({"user": message});
    });

    final response = await http.post(
      Uri.parse("http://192.168.1.5:8000/chatbot/ask/"),
      headers: {"Content-Type": "application/json"},
      body: jsonEncode({
        "query": message,
        "language": _languageCodes[_selectedLanguage], // ✅ send code
      }),
    );

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      _handleBotResponse(data);
    } else {
      setState(() {
        _messages.add({"bot": "⚠️ Server error"});
      });
    }
  }

  Future<void> _handleBotResponse(Map<String, dynamic> data) async {
    String botText = data["answer"] ?? "No response";
    _messages.add({"bot": botText});
    setState(() {});

    if (data["audio_base64"] != null) {
      Uint8List audioBytes = base64Decode(data["audio_base64"]);
      await _audioPlayer.play(BytesSource(audioBytes));
    }
  }

  Future<void> _uploadPDF() async {
    FilePickerResult? result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );

    if (result != null && result.files.single.path != null) {
      String filePath = result.files.single.path!;
      String fileName = result.files.single.name;

      setState(() {
        _isUploading = true;
        _uploadedFileName = null;
      });

      var request = http.MultipartRequest(
        'POST',
        Uri.parse("http://192.168.1.5:8000/chatbot/upload_pdf/"),
      );

      // ✅ Send language codes
      request.fields['input_lang'] = _languageCodes[_pdfInputLanguage]!;
      request.fields['output_lang'] = _languageCodes[_summaryOutputLanguage]!;

      request.files.add(await http.MultipartFile.fromPath('file', filePath));
      var response = await request.send();

      setState(() {
        _isUploading = false;
        if (response.statusCode == 200) {
          _uploadedFileName = fileName;
        } else {
          _uploadedFileName = "❌ Upload failed";
        }
      });
    }
  }

  Future<void> _summarizePDF() async {
    final response = await http.post(
      Uri.parse("http://192.168.1.5:8000/chatbot/summarize_pdf/"),
      headers: {"Content-Type": "application/json"},
      body: jsonEncode({
        "input_lang": _languageCodes[_pdfInputLanguage], // ✅ code
        "output_lang": _languageCodes[_summaryOutputLanguage], // ✅ code
      }),
    );

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      _messages.add({"bot": "📄 Summary: ${data["summary"]}"});
      setState(() {});
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text("Failed to summarize PDF")));
    }
  }

  @override
  void dispose() {
    _recorder.closeRecorder();
    _controller.dispose();
    _audioPlayer.dispose();
    super.dispose();
  }

  Widget _buildMessage(Map<String, String> msg) {
    bool isUser = msg.containsKey("user");
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        padding: const EdgeInsets.all(14),
        constraints: const BoxConstraints(maxWidth: 250),
        decoration: BoxDecoration(
          color: isUser ? Colors.indigo[400] : Colors.grey[300],
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isUser ? 16 : 0),
            bottomRight: Radius.circular(isUser ? 0 : 16),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black12,
              blurRadius: 4,
              offset: const Offset(2, 2),
            ),
          ],
        ),
        child: Text(
          isUser ? msg["user"]! : msg["bot"]!,
          style: TextStyle(
            color: isUser ? Colors.white : Colors.black87,
            fontSize: 16,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          "📑 Legal Chatbot",
          style: TextStyle(color: Colors.white),
        ),
        backgroundColor: Colors.indigo[700],
        actions: [
          DropdownButton<String>(
            value: _selectedLanguage,
            dropdownColor: Colors.white,
            underline: const SizedBox(),
            items: _languages
                .map((lang) => DropdownMenuItem(value: lang, child: Text(lang)))
                .toList(),
            onChanged: (val) {
              setState(() {
                _selectedLanguage = val!;
              });
            },
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Column(
        children: [
          // PDF language selection
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "Input Lang",
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    DropdownButton<String>(
                      value: _pdfInputLanguage,
                      items: _languages
                          .map(
                            (lang) => DropdownMenuItem(
                              value: lang,
                              child: Text(lang),
                            ),
                          )
                          .toList(),
                      onChanged: (val) {
                        setState(() {
                          _pdfInputLanguage = val!;
                        });
                      },
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "Output Lang",
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    DropdownButton<String>(
                      value: _summaryOutputLanguage,
                      items: _languages
                          .map(
                            (lang) => DropdownMenuItem(
                              value: lang,
                              child: Text(lang),
                            ),
                          )
                          .toList(),
                      onChanged: (val) {
                        setState(() {
                          _summaryOutputLanguage = val!;
                        });
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Upload + Summarize buttons (smaller)
          Container(
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.indigo[50],
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: Colors.black12,
                  blurRadius: 4,
                  offset: const Offset(2, 2),
                ),
              ],
            ),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    ElevatedButton.icon(
                      onPressed: _uploadPDF,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text("Upload"),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.indigo[600],
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: _summarizePDF,
                      icon: const Icon(Icons.description, size: 18),
                      label: const Text("Summarize"),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.indigo[600],
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_isUploading)
                  const CircularProgressIndicator()
                else if (_uploadedFileName != null)
                  Text(
                    "📂 $_uploadedFileName",
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Colors.black87,
                    ),
                  ),
              ],
            ),
          ),

          // Chat messages
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: _messages.length,
              itemBuilder: (ctx, i) => _buildMessage(_messages[i]),
            ),
          ),

          // Input row
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black12,
                  blurRadius: 4,
                  offset: const Offset(0, -2),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    decoration: InputDecoration(
                      hintText: "Ask your query...",
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide.none,
                      ),
                      filled: true,
                      fillColor: Colors.grey[200],
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.send, color: Colors.indigo),
                  onPressed: () {
                    if (_controller.text.isNotEmpty) {
                      _sendMessage(_controller.text);
                      _controller.clear();
                    }
                  },
                ),
                IconButton(
                  icon: Icon(
                    _isRecording ? Icons.stop : Icons.mic,
                    color: _isRecording ? Colors.red : Colors.indigo,
                  ),
                  onPressed: _toggleRecording,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
