import { useDispatch, useSelector } from "react-redux";
import { useEffect, useRef, useState } from "react";
import { Sparkles, UploadCloud, FileText, Send, User } from "lucide-react";
import {
  addUserMessage,
  applyAgentResult,
  addErrorMessage,
  setProcessing,
  setExtractionProgress,
} from "../store/complaintSlice";
import { sendChatMessage, uploadComplaintDocument } from "../api/client";

const ACCEPTED_EXTENSIONS = [".pdf", ".docx", ".txt", ".eml"];

export default function CopilotPanel() {
  const dispatch = useDispatch();
  const { complaint, messages, isProcessing, extractionProgress } = useSelector(
    (s) => s.complaint
  );
  const [input, setInput] = useState("");
  const [dragActive, setDragActive] = useState(false);
  const fileInputRef = useRef(null);
  const threadRef = useRef(null);

  useEffect(() => {
    if (threadRef.current) {
      threadRef.current.scrollTop = threadRef.current.scrollHeight;
    }
  }, [messages, isProcessing]);

  const runAgentText = async (text) => {
    dispatch(addUserMessage(text));
    dispatch(setProcessing(true));
    try {
      const data = await sendChatMessage(text, complaint.id);
      dispatch(applyAgentResult(data));
    } catch (err) {
      dispatch(
        addErrorMessage(
          "I couldn't reach the AIVOA backend. Please check the server is running and try again."
        )
      );
    }
  };

  const handleSend = async () => {
    const trimmed = input.trim();
    if (!trimmed || isProcessing) return;
    setInput("");
    await runAgentText(trimmed);
  };

  const isAllowedFile = (file) =>
    ACCEPTED_EXTENSIONS.some((ext) => file.name.toLowerCase().endsWith(ext));

  const handleFile = async (file) => {
    if (!file) return;
    if (!isAllowedFile(file)) {
      dispatch(addErrorMessage("Unsupported file type. Please upload PDF, DOCX, TXT, or EML."));
      return;
    }
    if (file.size > 10 * 1024 * 1024) {
      dispatch(addErrorMessage("File exceeds the 10MB size limit."));
      return;
    }

    dispatch(addUserMessage(`📎 Uploaded document: ${file.name}`));
    dispatch(setProcessing(true));
    dispatch(setExtractionProgress(5));

    try {
      const data = await uploadComplaintDocument(file, complaint.id, (pct) => {
        dispatch(setExtractionProgress(Math.min(pct, 90)));
      });
      dispatch(setExtractionProgress(100));
      dispatch(applyAgentResult(data));
    } catch (err) {
      dispatch(
        addErrorMessage(
          err?.response?.data?.detail ||
            "Failed to process the document. Please try again."
        )
      );
    }
  };

  const onDrop = (e) => {
    e.preventDefault();
    setDragActive(false);
    const file = e.dataTransfer.files?.[0];
    handleFile(file);
  };

  return (
    <section className="panel copilot-panel">
      <div className="copilot-panel__header">
        <div className="copilot-panel__title-row">
          <div className="copilot-panel__title">
            <Sparkles size={16} color="var(--color-primary)" />
            AIVOA Copilot
          </div>
          <span className="beta-tag">BETA</span>
        </div>
        <p className="copilot-panel__subtitle">Drop complaint files or paste text below.</p>
      </div>

      <div
        className={`dropzone ${dragActive ? "dropzone--active" : ""}`}
        onClick={() => fileInputRef.current?.click()}
        onDragOver={(e) => {
          e.preventDefault();
          setDragActive(true);
        }}
        onDragLeave={() => setDragActive(false)}
        onDrop={onDrop}
      >
        <div className="dropzone__icon">
          <UploadCloud size={22} />
        </div>
        <div className="dropzone__text">Drag &amp; drop complaint document here</div>
        <div className="dropzone__hint">or click to browse</div>
        <input
          ref={fileInputRef}
          type="file"
          hidden
          accept={ACCEPTED_EXTENSIONS.join(",")}
          onChange={(e) => handleFile(e.target.files?.[0])}
        />
      </div>

      <div className="dropzone__formats">
        <FileText size={13} style={{ marginTop: 1 }} />
        <span>Supported formats: PDF, DOCX, TXT, EML. Max file size: 10MB</span>
      </div>

      {isProcessing && extractionProgress > 0 && (
        <div className="progress-wrap">
          <div className="progress-wrap__label">
            <span>EXTRACTION PROGRESS</span>
            <span>{extractionProgress}%</span>
          </div>
          <div className="progress-track">
            <div className="progress-fill" style={{ width: `${extractionProgress}%` }} />
          </div>
          <div className="progress-wrap__status">
            Analyzing document content and extracting key details. Please wait, this may take a
            few moments.
          </div>
        </div>
      )}

      <div className="chat-thread" ref={threadRef}>
        {messages.map((m, idx) => (
          <div
            key={idx}
            className={`chat-msg chat-msg--${m.role} ${m.isError ? "chat-msg--error" : ""}`}
          >
            <div className="chat-msg__avatar">
              {m.role === "assistant" ? <Sparkles size={13} /> : <User size={13} />}
            </div>
            <div className="chat-msg__bubble">{m.content}</div>
          </div>
        ))}
        {isProcessing && (
          <div className="chat-msg chat-msg--assistant">
            <div className="chat-msg__avatar">
              <Sparkles size={13} />
            </div>
            <div className="chat-msg__bubble">
              <div className="typing-dots">
                <span></span>
                <span></span>
                <span></span>
              </div>
            </div>
          </div>
        )}
      </div>

      <div className="chat-input-row">
        <input
          type="text"
          placeholder="Type a message or paste a complaint..."
          value={input}
          disabled={isProcessing}
          onChange={(e) => setInput(e.target.value)}
          onKeyDown={(e) => e.key === "Enter" && handleSend()}
        />
        <button className="icon-btn" onClick={handleSend} disabled={isProcessing || !input.trim()}>
          <Send size={14} />
        </button>
      </div>
      <p className="chat-disclaimer">AI responses may contain errors. Please verify information.</p>
      <p className="powered-by">POWERED BY LANGGRAPH</p>
    </section>
  );
}
