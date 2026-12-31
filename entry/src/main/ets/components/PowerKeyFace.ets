// Only the cap moves. Its lighting changes on VPN state transitions, never on traffic updates.
@Component
export struct PowerKeyFace {
  @Prop @Watch('draw') light: 'off' | 'pending' | 'on' = 'off';
  private readonly ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));

  private draw(): void {
    const ctx = this.ctx;
    const raised = this.light === 'off';
    const pending = this.light === 'pending';
    const glow = pending ? '#FFAC32' : (raised ? '#FF3349' : '#00F480');
    const light = pending ? '#FFE4A1' : (raised ? '#FF8882' : '#6CFFB0');
    ctx.clearRect(0, 0, 84, 84);
    ctx.save();

    // The upper bevel catches light when raised and sits in shadow when latched.
    const rim = ctx.createLinearGradient(0, 0, 0, 84);
    rim.addColorStop(0, raised ? '#91A6BD' : '#0A1B2C');
    rim.addColorStop(0.5, raised ? '#43566B' : '#253E4B');
    rim.addColorStop(1, raised ? '#1B2B3E' : '#506876');
    ctx.beginPath();
    ctx.arc(42, 42, 42, 0, Math.PI * 2);
    ctx.fillStyle = rim;
    ctx.fill();

    const face = ctx.createLinearGradient(0, 0, 0, 84);
    face.addColorStop(0, raised ? '#40546D' : '#0A1827');
    face.addColorStop(0.48, raised ? '#25364D' : '#162B39');
    face.addColorStop(1, raised ? '#152439' : '#253F4D');
    ctx.beginPath();
    ctx.arc(42, 42, 41.2, 0, Math.PI * 2);
    ctx.fillStyle = face;
    ctx.fill();

    // Reuse one recessed path for the bevel, light spill and bright inner stroke.
    ctx.beginPath();
    ctx.arc(42, 43, 15.5, -0.30 * Math.PI, 1.30 * Math.PI);
    ctx.moveTo(42, 25.5);
    ctx.lineTo(42, 41.5);
    ctx.lineCap = 'round';
    ctx.lineWidth = 5.8;
    ctx.strokeStyle = '#091626';
    ctx.shadowColor = glow;
    // Canvas shadowBlur takes px, while path dimensions use vp.
    ctx.shadowBlur = this.getUIContext().vp2px(11);
    ctx.stroke();
    ctx.lineWidth = 4.2;
    ctx.strokeStyle = glow;
    ctx.shadowBlur = this.getUIContext().vp2px(3.5);
    ctx.stroke();
    ctx.lineWidth = 2.9;
    ctx.strokeStyle = light;
    ctx.shadowBlur = 0;
    ctx.stroke();
    ctx.restore();
  }

  build() {
    Canvas(this.ctx)
      .width(84).height(84)
      .onReady(() => this.draw())
  }
}
