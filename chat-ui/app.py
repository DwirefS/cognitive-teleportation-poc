"""
Cognitive Teleportation PoC - Gradio Chat UI
Connects to NVIDIA NIM for inference with LoRA adapter support
"""

import os
import logging
from typing import Optional, List, Tuple
import gradio as gr
from openai import OpenAI, APIError, APIConnectionError
import sys

# Logging configuration
logging.basicConfig(
    level=logging.getenv("LOG_LEVEL", "INFO"),
    format="%(asctime)s - %(name)s - %(levelname)s - %(message)s"
)
logger = logging.getLogger(__name__)

# Configuration from environment variables
NIM_API_URL = os.getenv("NIM_API_URL", "http://nim-service:8000/v1")
APP_TITLE = os.getenv("APP_TITLE", "Cognitive Teleportation PoC")
CLOUD_LOCATION = os.getenv("CLOUD_LOCATION", "Unknown")

# Global variables
client = None
available_adapters: List[str] = []
current_adapter: Optional[str] = None
connected_endpoint: Optional[str] = None
current_model: Optional[str] = None


def initialize_client() -> bool:
    """Initialize OpenAI client pointing to NIM API"""
    global client, connected_endpoint, current_model

    try:
        logger.info(f"Initializing client with NIM API URL: {NIM_API_URL}")
        client = OpenAI(
            api_key="not-needed-for-nim",  # NIM doesn't require auth by default
            base_url=NIM_API_URL
        )
        connected_endpoint = NIM_API_URL

        # Test connection and get model info
        try:
            models_response = client.models.list()
            if models_response.data:
                current_model = models_response.data[0].id
                logger.info(f"Connected to NIM. Available model: {current_model}")
                return True
        except Exception as e:
            logger.warning(f"Could not fetch models: {e}")
            # Still return True as client might be initializing
            return True

    except Exception as e:
        logger.error(f"Failed to initialize client: {e}")
        return False


def fetch_available_adapters() -> List[str]:
    """Fetch list of available LoRA adapters from NIM"""
    global available_adapters, client

    try:
        if client is None:
            logger.warning("Client not initialized, cannot fetch adapters")
            return ["default"]

        logger.info("Fetching available adapters from NIM")
        models_response = client.models.list()

        adapters = []
        if models_response.data:
            for model in models_response.data:
                # Adapt based on actual NIM response format
                model_name = model.id if hasattr(model, 'id') else str(model)
                adapters.append(model_name)

        available_adapters = adapters if adapters else ["default"]
        logger.info(f"Found adapters: {available_adapters}")
        return available_adapters

    except (APIConnectionError, APIError) as e:
        logger.error(f"Failed to fetch adapters from NIM: {e}")
        return ["default"]
    except Exception as e:
        logger.error(f"Unexpected error fetching adapters: {e}")
        return ["default"]


def stream_chat_response(
    message: str,
    history: List[Tuple[str, str]],
    adapter: str,
    temperature: float = 0.7,
    max_tokens: int = 1024
) -> str:
    """Stream chat response from NIM with selected adapter"""
    global client, current_adapter

    if client is None:
        yield "Error: NIM connection not initialized. Please wait and try again."
        return

    current_adapter = adapter

    try:
        # Build conversation history for context
        messages = []

        # Add system message with adapter info
        system_prompt = f"You are a helpful assistant powered by Nemotron-3-Nano model"
        if adapter and adapter != "default":
            system_prompt += f" with {adapter} adapter"
        system_prompt += "."

        messages.append({"role": "system", "content": system_prompt})

        # Add conversation history
        for human_msg, assistant_msg in history:
            messages.append({"role": "user", "content": human_msg})
            if assistant_msg:  # Only add if assistant has responded
                messages.append({"role": "assistant", "content": assistant_msg})

        # Add current message
        messages.append({"role": "user", "content": message})

        logger.info(f"Sending request to NIM with adapter: {adapter}")

        # Stream response from NIM
        response_text = ""
        with client.chat.completions.create(
            model=current_model or "nemotron-3-nano-30b",
            messages=messages,
            temperature=temperature,
            max_tokens=max_tokens,
            stream=True
        ) as stream:
            for chunk in stream:
                if chunk.choices[0].delta.content:
                    token = chunk.choices[0].delta.content
                    response_text += token
                    yield response_text

        logger.info(f"Response completed. Total tokens: {len(response_text.split())}")

    except APIConnectionError as e:
        error_msg = f"Connection Error: Cannot reach NIM at {NIM_API_URL}. Is the inference service running?"
        logger.error(error_msg)
        yield error_msg

    except APIError as e:
        error_msg = f"NIM API Error: {str(e)}"
        logger.error(error_msg)
        yield error_msg

    except Exception as e:
        error_msg = f"Unexpected error: {str(e)}"
        logger.error(error_msg)
        yield error_msg


def get_system_info() -> str:
    """Get system information for the System Info tab"""
    info = f"""
    **Cognitive Teleportation PoC - System Information**

    **Connected Endpoint:**
    {connected_endpoint or 'Not connected'}

    **Current Model:**
    {current_model or 'Loading...'}

    **Active Adapter:**
    {current_adapter or 'Default (no adapter)'}

    **Available Adapters:**
    {', '.join(available_adapters) if available_adapters else 'None loaded'}

    **Cloud Location:**
    {CLOUD_LOCATION}

    **Application:**
    {APP_TITLE}
    """
    return info


def adapter_change_handler(adapter_name: str) -> str:
    """Handle adapter selection change"""
    global current_adapter
    current_adapter = adapter_name
    logger.info(f"Adapter changed to: {adapter_name}")
    return f"Selected adapter: {adapter_name}"


# Initialize on startup
def startup():
    """Initialize application on startup"""
    logger.info(f"Starting {APP_TITLE}")
    logger.info(f"NIM API URL: {NIM_API_URL}")
    logger.info(f"Cloud Location: {CLOUD_LOCATION}")

    if not initialize_client():
        logger.error("Failed to initialize NIM client")
        sys.exit(1)

    # Fetch available adapters
    fetch_available_adapters()


# Gradio UI Components
def create_ui():
    """Create Gradio chat interface"""

    with gr.Blocks(
        title=APP_TITLE,
        theme=gr.themes.Soft()
    ) as app:
        # Header
        gr.Markdown(f"# {APP_TITLE}")
        gr.Markdown(f"**Location:** {CLOUD_LOCATION} | **Endpoint:** {NIM_API_URL}")

        with gr.Tabs():
            # Chat Tab
            with gr.Tab("Chat"):
                with gr.Row():
                    with gr.Column(scale=4):
                        # Chat interface
                        chatbot = gr.Chatbot(
                            label="Chat",
                            height=500,
                            show_label=True,
                            scale=1
                        )

                        # Input area
                        with gr.Row():
                            msg = gr.Textbox(
                                label="Message",
                                placeholder="Type your message here...",
                                scale=5,
                                container=False
                            )
                            submit_btn = gr.Button(
                                "Send",
                                scale=1,
                                variant="primary"
                            )

                    with gr.Column(scale=1):
                        # Controls sidebar
                        gr.Markdown("### Controls")

                        # Adapter selector
                        adapter_dropdown = gr.Dropdown(
                            choices=available_adapters or ["default"],
                            value=available_adapters[0] if available_adapters else "default",
                            label="LoRA Adapter",
                            info="Select model adapter/configuration"
                        )

                        adapter_status = gr.Textbox(
                            label="Adapter Status",
                            value=f"Selected: {available_adapters[0] if available_adapters else 'default'}",
                            interactive=False,
                            lines=2
                        )

                        # Model parameters
                        temperature = gr.Slider(
                            minimum=0.0,
                            maximum=2.0,
                            step=0.1,
                            value=0.7,
                            label="Temperature",
                            info="Higher = more creative"
                        )

                        max_tokens = gr.Slider(
                            minimum=256,
                            maximum=4096,
                            step=256,
                            value=1024,
                            label="Max Tokens",
                            info="Response length"
                        )

                        # Refresh adapters button
                        refresh_btn = gr.Button(
                            "Refresh Adapters",
                            variant="secondary",
                            scale=1
                        )

                # Chat interaction logic
                def update_on_adapter_change(adapter_name):
                    return adapter_change_handler(adapter_name)

                def process_chat(message, history, adapter, temp, max_tok):
                    """Process chat message and stream response"""
                    for response in stream_chat_response(
                        message=message,
                        history=history,
                        adapter=adapter,
                        temperature=temp,
                        max_tokens=max_tok
                    ):
                        yield response

                # Event handlers
                submit_btn.click(
                    process_chat,
                    inputs=[msg, chatbot, adapter_dropdown, temperature, max_tokens],
                    outputs=chatbot,
                    queue=True
                ).then(
                    lambda: "",
                    outputs=msg
                )

                msg.submit(
                    process_chat,
                    inputs=[msg, chatbot, adapter_dropdown, temperature, max_tokens],
                    outputs=chatbot,
                    queue=True
                ).then(
                    lambda: "",
                    outputs=msg
                )

                adapter_dropdown.change(
                    update_on_adapter_change,
                    inputs=adapter_dropdown,
                    outputs=adapter_status
                )

                def refresh_adapters():
                    new_adapters = fetch_available_adapters()
                    return (
                        gr.Dropdown(choices=new_adapters),
                        f"Refreshed: Found {len(new_adapters)} adapters"
                    )

                refresh_btn.click(
                    refresh_adapters,
                    outputs=[adapter_dropdown, adapter_status]
                )

            # System Info Tab
            with gr.Tab("System Info"):
                with gr.Column():
                    gr.Markdown("### System Information")

                    info_display = gr.Markdown(get_system_info())

                    refresh_info_btn = gr.Button("Refresh Info")

                    def refresh_info():
                        return get_system_info()

                    refresh_info_btn.click(
                        refresh_info,
                        outputs=info_display
                    )

    return app


if __name__ == "__main__":
    # Startup initialization
    startup()

    # Create and launch UI
    app = create_ui()

    # Launch Gradio app
    app.launch(
        server_name="0.0.0.0",
        server_port=7860,
        share=False,
        show_error=True,
        quiet=False
    )
