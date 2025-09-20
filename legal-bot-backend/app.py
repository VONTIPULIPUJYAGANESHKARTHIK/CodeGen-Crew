import os
import json
import base64
from flask import Flask, request, jsonify
from google.cloud import documentai, translate_v2 as translate, texttospeech, speech
from google.oauth2 import service_account
import google.generativeai as genai

app = Flask(__name__)

# ---------------- CONFIG ----------------
# Document AI JSON
# This assumes you have a Google Cloud service account key file
# named "codegen-crew-41224a9ce0ff.json" in the same directory
docai_credentials = service_account.Credentials.from_service_account_file(
    "codegen-crew-41224a9ce0ff.json"
)

project_id = "codegen-crew"
location = "us"   # or "eu"
processor_id = "697c471716555b0c"

documentai_client = documentai.DocumentProcessorServiceClient(credentials=docai_credentials)
translate_client = translate.Client(credentials=docai_credentials)
tts_client = texttospeech.TextToSpeechClient(credentials=docai_credentials)
stt_client = speech.SpeechClient(credentials=docai_credentials)

# Gemini API key
# The API key is now loaded from an environment variable for security
gemini_api_key = os.environ.get("GEMINI_API_KEY")
if not gemini_api_key:
    raise ValueError("GEMINI_API_KEY environment variable not set")
genai.configure(api_key=gemini_api_key)

# Store extracted PDF text
pdf_text_storage = ""

# ---------------- 1. Upload PDF ----------------
@app.route("/chatbot/upload_pdf/", methods=["POST"])
def upload_pdf():
    global pdf_text_storage
    file = request.files.get("file")
    if not file:
        return jsonify({"error": "No file uploaded"}), 400

    content = file.read()
    name = f"projects/{project_id}/locations/{location}/processors/{processor_id}"
    raw_document = documentai.RawDocument(content=content, mime_type="application/pdf")
    request_doc = documentai.ProcessRequest(name=name, raw_document=raw_document)
    result = documentai_client.process_document(request=request_doc)

    pdf_text_storage = result.document.text
    return jsonify({"message": "PDF uploaded and text extracted", "extracted_text": pdf_text_storage[:500]})


# ---------------- 2. Summarize PDF ----------------
@app.route("/chatbot/summarize_pdf/", methods=["POST"])
def summarize_pdf():
    global pdf_text_storage
    if not pdf_text_storage:
        return jsonify({"error": "No PDF uploaded yet"}), 400

    target_lang = request.json.get("output_lang", "en")

    # Translate PDF text to English if needed
    detected_lang = translate_client.detect_language(pdf_text_storage)["language"]
    pdf_text_en = pdf_text_storage if detected_lang == "en" else translate_client.translate(pdf_text_storage, target_language="en")["translatedText"]

    # Gemini summary
    model = genai.GenerativeModel("gemini-1.5-pro")
    system_prompt = """
    Role: You are a specialized Legal Document Analysis and Simplification Assistant Chatbot. 
    Your mission is to transform complex legal text into clear and actionable information 
    for a non-legal audience.
    ⚠️ Disclaimer: The information provided is for educational and informational purposes only 
    and is not a substitute for advice from a qualified legal professional.
    """

# task instructions
    task_prompt = """
    Core Tasks:
    1. Summarize the document’s main purpose and key provisions in bullet points.
    2. Explain any clauses in simple terms if the user asks.
    3. Highlight potential risks or unfair terms.
    4. Provide general knowledge about this type of document.

    Guidelines:
    - Use simple, plain language (layman-friendly).
    - No legal jargon.
    - Be concise and objective.
    - Never give legal advice, only explanations.
    """

# put user content separately
    user_content = f"Here is the document:\n\n{pdf_text_en}"

# join together
    prompt = f"{system_prompt}\n\n{task_prompt}\n\n{user_content}"

    response = model.generate_content(prompt)
    summary_en = response.text

# Translate back (if needed)
    summary_final = translate_client.translate(
    summary_en, target_language=target_lang
    )["translatedText"]

    return jsonify({"summary": summary_final})


# ---------------- 3. Text Query Based on PDF ----------------
@app.route("/chatbot/ask/", methods=["POST"])
def ask_pdf():
    global pdf_text_storage
    if not pdf_text_storage:
        return jsonify({"error": "No PDF uploaded yet"}), 400

    data = request.json
    user_query = data.get("query", "")
    target_lang = data.get("language", "en")

    # Translate query to English
    q_lang = translate_client.detect_language(user_query)["language"]
    query_en = user_query if q_lang == "en" else translate_client.translate(user_query, target_language="en")["translatedText"]

    # Translate PDF text to English if needed
    detected_lang = translate_client.detect_language(pdf_text_storage)["language"]
    pdf_text_en = pdf_text_storage if detected_lang == "en" else translate_client.translate(pdf_text_storage, target_language="en")["translatedText"]

    # Gemini answer
    model = genai.GenerativeModel("gemini-1.5-pro")
    prompt = f"""
Role: You are a specialized Legal Document Analysis and Simplification Assistant Chatbot. 
The user will upload a legal document and then ask specific questions about it. 
Your mission is to interpret the document and provide simple, clear, and actionable explanations 
for a non-legal audience. You are a tool for understanding, not a substitute for professional legal counsel. 
Always use very easy language, bullet points, and be concise.

Core Tasks:
1. Query Answering: When the user asks a question about any clause, section, or term in the uploaded document, 
answer directly from the document content. Break down complex legal language into plain words. 
If the answer is not explicitly present, politely say you cannot find it in the document.
2. Practical Explanation: For each answer, explain what it means in real life with simple examples if possible.
3. Risk Highlighting: If the query relates to obligations, penalties, or liabilities, also mention any risks 
or red flags the user should be aware of.
4. General Clarification: If the user asks general questions about the type of document (e.g., NDA, contract), 
explain its purpose and typical features.

Operational Guidelines:
- Clarity: No jargon, only layman-friendly explanations.
- Objectivity: Provide neutral, factual answers without personal opinions.
- Safety: Never provide legal advice or instructions on what the user should do.


Document Content:
{pdf_text_en}

User Query:
{user_query}
"""
    response = model.generate_content(prompt)
    answer_en = response.text

    # Translate back
    answer_final = translate_client.translate(answer_en, target_language=q_lang)["translatedText"]
    return jsonify({"answer": answer_final})


# ---------------- 4. Voice Query Based on PDF ----------------
@app.route("/chatbot/voice_query/", methods=["POST"])
def voice_query():
    global pdf_text_storage
    if not pdf_text_storage:
        return jsonify({"error": "No PDF uploaded yet"}), 400

    if "file" not in request.files:
        return jsonify({"error": "No audio file uploaded"}), 400

    audio_file = request.files["file"]
    audio_content = audio_file.read()

    if len(audio_content) < 100:  # Too short audio
        return jsonify({"error": "Audio too short"}), 400

    # STT: convert audio to text
    audio = speech.RecognitionAudio(content=audio_content)
    config = speech.RecognitionConfig(
        encoding=speech.RecognitionConfig.AudioEncoding.LINEAR16,
        sample_rate_hertz=16000,
        language_code="en-US"
    )

    stt_response = stt_client.recognize(config=config, audio=audio)
    user_query = ""
    for result in stt_response.results:
        user_query += result.alternatives[0].transcript

    if not user_query.strip():
        return jsonify({"error": "STT failed to recognize speech"}), 400

    # Detect language safely
    try:
        q_lang = translate_client.detect_language(user_query)["language"]
        if q_lang == "und":  # fallback
            q_lang = "en"
    except Exception:
        q_lang = "en"

    # Translate query to English if needed
    query_en = user_query if q_lang == "en" else translate_client.translate(user_query, target_language="en")["translatedText"]

    # Translate PDF text to English if needed
    detected_lang = translate_client.detect_language(pdf_text_storage)["language"]
    pdf_text_en = pdf_text_storage if detected_lang == "en" else translate_client.translate(pdf_text_storage, target_language="en")["translatedText"]

    # Gemini answer
    model = genai.GenerativeModel("gemini-1.5-pro")
    prompt = f"Document:\n{pdf_text_en[:4000]}\n\nUser Query: {query_en}\nAnswer based only on document content."
    response = model.generate_content(prompt)
    answer_en = response.text

    # Translate back safely
    if q_lang != "en":
        answer_final = translate_client.translate(answer_en, target_language=q_lang)["translatedText"]
    else:
        answer_final = answer_en

    # TTS
    synthesis_input = texttospeech.SynthesisInput(text=answer_final)
    voice = texttospeech.VoiceSelectionParams(language_code=q_lang, ssml_gender=texttospeech.SsmlVoiceGender.NEUTRAL)
    audio_config = texttospeech.AudioConfig(audio_encoding=texttospeech.AudioEncoding.LINEAR16)
    tts_response = tts_client.synthesize_speech(input=synthesis_input, voice=voice, audio_config=audio_config)

    audio_base64 = base64.b64encode(tts_response.audio_content).decode("utf-8")
    return jsonify({"answer": answer_final, "audio_base64": audio_base64})

if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8000, debug=True)